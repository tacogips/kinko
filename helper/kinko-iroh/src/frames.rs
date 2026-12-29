use std::io::{self, Read, Write};

use tokio::sync::{mpsc, oneshot};
use tokio::time::Instant;
use zeroize::Zeroizing;

pub const MAX_BODY: usize = 65_536;
const PIPE_CAPACITY: usize = 16;

pub const HELLO: u8 = 0x01;
pub const READY: u8 = 0x02;
pub const PEER: u8 = 0x03;
pub const CONNECTED: u8 = 0x04;
pub const CONTENT: u8 = 0x05;
pub const END: u8 = 0x06;
pub const DONE: u8 = 0x07;
pub const FAILED: u8 = 0x0f;

pub const SERVE: u8 = 0x41;
pub const FETCH: u8 = 0x42;
pub const REFUSE: u8 = 0x43;
pub const RELEASE: u8 = 0x44;
pub const SEND_CONTENT: u8 = 0x45;
pub const SEND_END: u8 = 0x46;
pub const ACCEPT: u8 = 0x47;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Failure {
    Setup = 1,
    Unreachable = 2,
    Refused = 3,
    Lost = 4,
    Protocol = 5,
    Pipe, // The parent has gone. There is no frame to send.
}

pub struct Frame {
    pub kind: u8,
    pub body: Zeroizing<Vec<u8>>,
    pub received: Instant,
}

impl Frame {
    pub fn read(input: &mut impl Read) -> Result<Option<Self>, Failure> {
        let mut head = [0; 5];
        loop {
            match input.read(&mut head[..1]) {
                Ok(0) => return Ok(None),
                Ok(_) => break,
                Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                Err(_) => return Err(Failure::Pipe),
            }
        }
        input
            .read_exact(&mut head[1..])
            .map_err(|_| Failure::Protocol)?;
        let kind = head[0];
        let size = u32::from_le_bytes(head[1..].try_into().unwrap()) as usize;
        let valid = match kind {
            SERVE => (38..=293).contains(&size),
            FETCH => (104..=766).contains(&size),
            REFUSE | RELEASE => size == 4,
            SEND_CONTENT => (1..=MAX_BODY).contains(&size),
            SEND_END | ACCEPT => size == 0,
            _ => false,
        };
        if !valid {
            return Err(Failure::Protocol);
        }
        let mut body = Zeroizing::new(vec![0; size]);
        input.read_exact(&mut body).map_err(|_| Failure::Protocol)?;
        Ok(Some(Self {
            kind,
            body,
            received: Instant::now(),
        }))
    }

    fn write(&self, output: &mut impl Write) -> io::Result<()> {
        let mut head = [self.kind, 0, 0, 0, 0];
        head[1..].copy_from_slice(&(self.body.len() as u32).to_le_bytes());
        output.write_all(&head)?;
        output.write_all(&self.body)?;
        output.flush()
    }
}

pub struct Input {
    pub frames: mpsc::Receiver<Result<Frame, Failure>>,
    pub eof: oneshot::Receiver<()>,
}

pub fn stdin() -> io::Result<Input> {
    let (sender, frames) = mpsc::channel(PIPE_CAPACITY);
    let (notice, eof) = oneshot::channel();
    let runtime = tokio::runtime::Handle::current();
    std::thread::Builder::new().spawn(move || {
        let mut input = io::stdin().lock();
        loop {
            // Reserve before reading so even a frame in progress fits the queue limit.
            let Ok(place) = runtime.block_on(sender.reserve()) else {
                break;
            };
            match Frame::read(&mut input) {
                Ok(Some(frame)) => place.send(Ok(frame)),
                Ok(None) | Err(Failure::Pipe) => {
                    let _ = notice.send(());
                    break;
                }
                Err(err) => {
                    place.send(Err(err));
                    break;
                }
            }
        }
    })?;
    Ok(Input { frames, eof })
}

pub type Frames = mpsc::Receiver<Result<Frame, Failure>>;

pub async fn next(input: &mut Frames) -> Result<Frame, Failure> {
    input.recv().await.ok_or(Failure::Pipe)?
}

pub async fn unexpected(input: &mut Frames) -> Failure {
    next(input).await.err().unwrap_or(Failure::Protocol)
}

pub struct Output {
    queue: mpsc::Sender<(Frame, oneshot::Sender<io::Result<()>>)>,
}

impl Output {
    pub fn stdout() -> io::Result<Self> {
        let (queue, mut frames) = mpsc::channel::<(Frame, oneshot::Sender<io::Result<()>>)>(1);
        std::thread::Builder::new().spawn(move || {
            let mut output = io::stdout().lock();
            while let Some((frame, reply)) = frames.blocking_recv() {
                let result = frame.write(&mut output);
                let stop = result.is_err();
                let _ = reply.send(result);
                if stop {
                    break;
                }
            }
        })?;
        Ok(Self { queue })
    }

    #[cfg(test)]
    pub fn channel() -> (Self, mpsc::Receiver<Frame>) {
        let (queue, mut incoming) = mpsc::channel::<(Frame, oneshot::Sender<io::Result<()>>)>(1);
        let (output, receiver) = mpsc::channel(1);
        tokio::spawn(async move {
            while let Some((frame, reply)) = incoming.recv().await {
                let result = output
                    .send(frame)
                    .await
                    .map_err(|_| io::ErrorKind::BrokenPipe.into());
                let _ = reply.send(result);
            }
        });
        (Self { queue }, receiver)
    }

    pub async fn send(&self, kind: u8, body: impl Into<Vec<u8>>) -> Result<(), Failure> {
        self.send_owned(kind, Zeroizing::new(body.into())).await
    }

    pub async fn send_owned(&self, kind: u8, body: Zeroizing<Vec<u8>>) -> Result<(), Failure> {
        let (reply, flushed) = oneshot::channel();
        self.queue
            .send((
                Frame {
                    kind,
                    body,
                    received: Instant::now(),
                },
                reply,
            ))
            .await
            .map_err(|_| Failure::Pipe)?;
        flushed
            .await
            .map_err(|_| Failure::Pipe)?
            .map_err(|_| Failure::Pipe)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Split<'a>(&'a [u8]);

    impl Read for Split<'_> {
        fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
            let len = out.len().min(1);
            self.0.read(&mut out[..len])
        }
    }

    #[test]
    fn split_oversized_unknown_and_truncated_frames() {
        let mut input = Split(&[REFUSE, 4, 0, 0, 0, 1, 2, 3, 4, ACCEPT, 0, 0, 0, 0]);
        let first = Frame::read(&mut input).unwrap().unwrap();
        assert_eq!(first.kind, REFUSE);
        assert_eq!(&first.body[..], &[1, 2, 3, 4]);
        assert_eq!(Frame::read(&mut input).unwrap().unwrap().kind, ACCEPT);
        assert!(Frame::read(&mut input).unwrap().is_none());

        for mut input in [
            &[SEND_CONTENT, 1, 0, 1, 0][..],
            &[0xff, 0, 0, 0, 0],
            &[SEND_CONTENT, 0, 0, 0, 0],
            &[SEND_CONTENT, 1, 0, 0, 0],
            &[SEND_END, 0, 0, 0],
            &[ACCEPT, 1, 0, 0, 0, 0],
        ] {
            assert_eq!(Frame::read(&mut input).err(), Some(Failure::Protocol));
        }
        let mut largest = vec![SEND_CONTENT, 0, 0, 1, 0];
        largest.resize(5 + MAX_BODY, 7);
        assert_eq!(
            Frame::read(&mut largest.as_slice())
                .unwrap()
                .unwrap()
                .body
                .len(),
            MAX_BODY
        );
    }
}
