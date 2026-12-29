use std::collections::VecDeque;
use std::time::Duration;

use iroh::endpoint::{Connection, ConnectionError, Incoming, RecvStream, SendStream};
use iroh::{Endpoint, EndpointAddr};
use tokio::task::JoinSet;
use tokio::time::{self, Instant};
use zeroize::Zeroizing;

use crate::endpoint::ALPN;
use crate::frames::{self, Failure, Frames, Output};

const MAX_INCOMING: usize = 8;
const GREETING_TIME: Duration = Duration::from_secs(5);
const CONFIRM_TIME: Duration = Duration::from_secs(3);

struct ConnectionGuard(Connection);

impl Drop for ConnectionGuard {
    fn drop(&mut self) {
        self.0.close(1u32.into(), b"");
    }
}

struct Peer {
    conn: ConnectionGuard,
    send: SendStream,
    recv: RecvStream,
    greeting: [u8; 32],
}

async fn greet(incoming: Incoming, deadline: Instant) -> Option<Peer> {
    time::timeout_at(deadline, async {
        let conn = ConnectionGuard(incoming.await.ok()?);
        let (send, mut recv) = conn.0.accept_bi().await.ok()?;
        let mut greeting = [0; 32];
        recv.read_exact(&mut greeting).await.ok()?;
        Some(Peer {
            conn,
            send,
            recv,
            greeting,
        })
    })
    .await
    .ok()
    .flatten()
}

pub struct IncomingPool<'a> {
    endpoint: &'a Endpoint,
    greetings: JoinSet<Option<Peer>>,
    waiting: VecDeque<Peer>,
    reported: Option<Connection>,
}

impl<'a> IncomingPool<'a> {
    pub fn new(endpoint: &'a Endpoint) -> Self {
        Self {
            endpoint,
            greetings: JoinSet::new(),
            waiting: VecDeque::new(),
            reported: None,
        }
    }

    fn reap(&mut self) {
        while let Some(result) = self.greetings.try_join_next() {
            if let Ok(Some(peer)) = result {
                self.waiting.push_back(peer);
            }
        }
        self.waiting
            .retain(|peer| peer.conn.0.close_reason().is_none());
        if self
            .reported
            .as_ref()
            .is_some_and(|conn| conn.close_reason().is_some())
        {
            self.reported = None;
        }
    }

    async fn progress(&mut self) -> Result<(), Failure> {
        tokio::select! {
            result = self.greetings.join_next(), if !self.greetings.is_empty() => {
                if let Some(Ok(Some(peer))) = result {
                    self.waiting.push_back(peer);
                }
            }
            incoming = self.endpoint.accept() => {
                let incoming = incoming.ok_or(Failure::Lost)?;
                self.reap();
                let total = self.greetings.len() + self.waiting.len() + usize::from(self.reported.is_some());
                if total >= MAX_INCOMING {
                    incoming.refuse();
                } else {
                    self.greetings.spawn(greet(incoming, Instant::now() + GREETING_TIME));
                }
            }
        }
        Ok(())
    }

    async fn question(&mut self) -> Result<Peer, Failure> {
        loop {
            self.reap();
            if let Some(peer) = self.waiting.pop_front() {
                self.reported = Some(peer.conn.0.clone());
                return Ok(peer);
            }
            self.progress().await?;
        }
    }

    pub async fn stop(&mut self) {
        self.waiting.clear();
        self.reported = None;
        self.greetings.shutdown().await;
    }
}

async fn refuse_incoming(endpoint: &Endpoint) {
    while let Some(incoming) = endpoint.accept().await {
        incoming.refuse();
    }
}

pub async fn serve(
    pool: &mut IncomingPool<'_>,
    input: &mut Frames,
    output: &Output,
) -> Result<(), Failure> {
    let mut number: u32 = 0;
    let peer = loop {
        let peer = tokio::select! {
            biased;
            error = frames::unexpected(input) => return Err(error),
            peer = pool.question() => peer?,
        };
        number = number.checked_add(1).ok_or(Failure::Protocol)?;
        let body = [
            number.to_le_bytes().as_slice(),
            peer.conn.0.remote_id().as_bytes(),
            &peer.greeting,
        ]
        .concat();
        output.send(frames::PEER, body).await?;
        let answer = loop {
            tokio::select! {
                biased;
                frame = frames::next(input) => break frame?,
                result = pool.progress() => result?,
            }
        };
        if answer.body.as_slice() != number.to_le_bytes() {
            return Err(Failure::Protocol);
        }
        match answer.kind {
            frames::REFUSE => {
                pool.reported = None;
                drop(peer);
            }
            frames::RELEASE => break peer,
            _ => return Err(Failure::Protocol),
        }
    };

    pool.stop().await;
    if peer.conn.0.close_reason().is_some() {
        return Err(Failure::Lost);
    }
    tokio::select! {
        result = send_payload(peer, input) => result?,
        () = refuse_incoming(pool.endpoint) => return Err(Failure::Lost),
    }
    output.send(frames::DONE, []).await
}

async fn send_payload(mut peer: Peer, input: &mut Frames) -> Result<(), Failure> {
    loop {
        let frame = tokio::select! {
            biased;
            early = peer.recv.read_chunk(1) => {
                return if early.is_err() { Err(Failure::Lost) } else { Err(Failure::Protocol) };
            }
            frame = frames::next(input) => frame?,
        };
        match frame.kind {
            frames::SEND_CONTENT => {
                tokio::select! {
                    biased;
                    early = peer.recv.read_chunk(1) => {
                        return if early.is_err() { Err(Failure::Lost) } else { Err(Failure::Protocol) };
                    }
                    result = peer.send.write_all(&frame.body) => result.map_err(|_| Failure::Lost)?,
                }
            }
            frames::SEND_END => break,
            _ => return Err(Failure::Protocol),
        }
    }
    peer.send.finish().map_err(|_| Failure::Lost)?;
    let confirm = tokio::select! {
        error = frames::unexpected(input) => return Err(error),
        result = peer.recv.read_chunk(1) => result.map_err(|_| Failure::Lost)?,
    };
    if confirm.as_deref() != Some(&[1][..]) {
        return Err(Failure::Protocol);
    }
    peer.conn.0.close(0u32.into(), b"");
    Ok(())
}

fn before_content(conn: &Connection) -> Failure {
    if let Some(ConnectionError::ApplicationClosed(close)) = conn.close_reason()
        && close.error_code == 1u32.into()
    {
        Failure::Refused
    } else {
        Failure::Lost
    }
}

pub async fn fetch(
    endpoint: &Endpoint,
    addr: EndpointAddr,
    greeting: [u8; 32],
    input: &mut Frames,
    output: &Output,
) -> Result<(), Failure> {
    if addr.is_empty() {
        return Err(Failure::Unreachable);
    }

    let conn = tokio::select! {
        error = frames::unexpected(input) => return Err(error),
        attempt = endpoint.connect(addr, ALPN) => ConnectionGuard(attempt.map_err(|_| Failure::Unreachable)?),
    };
    let (mut send, mut recv) = tokio::select! {
        error = frames::unexpected(input) => return Err(error),
        streams = conn.0.open_bi() => streams.map_err(|_| before_content(&conn.0))?,
    };
    tokio::select! {
        error = frames::unexpected(input) => return Err(error),
        result = send.write_all(&greeting) => result.map_err(|_| before_content(&conn.0))?,
    }
    output
        .send(frames::CONNECTED, *conn.0.remote_id().as_bytes())
        .await?;
    let mut received = false;
    loop {
        let mut buffer = Zeroizing::new(vec![0; frames::MAX_BODY]);
        let length = tokio::select! {
            biased;
            error = frames::unexpected(input) => return Err(error),
            result = recv.read(&mut buffer) => result.map_err(|_| {
                if received { Failure::Lost } else { before_content(&conn.0) }
            })?,
        };
        let Some(length) = length else {
            break;
        };
        received = true;
        buffer.truncate(length);
        output.send_owned(frames::CONTENT, buffer).await?;
    }
    output.send(frames::END, []).await?;
    if frames::next(input).await?.kind != frames::ACCEPT {
        return Err(Failure::Protocol);
    }
    confirm_received(&conn.0, &mut send).await;
    output.send(frames::DONE, []).await
}

async fn confirm_received(conn: &Connection, send: &mut SendStream) {
    let _ = time::timeout(CONFIRM_TIME, async {
        send.write_all(&[1]).await.ok()?;
        send.finish().ok()?;
        let _ = conn.closed().await;
        Some(())
    })
    .await;
}
