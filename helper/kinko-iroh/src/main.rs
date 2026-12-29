#![forbid(unsafe_code)]

mod endpoint;
mod frames;
mod transfer;

use std::future::{Future, pending};
use std::pin::Pin;
use std::time::Duration;

use tokio::sync::oneshot;
use tokio::time;

use crate::endpoint::Start;
use crate::frames::{Failure, Frames, Output};

fn main() {
    std::panic::set_hook(Box::new(|_| {}));
    let Ok(runtime) = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    else {
        return;
    };
    runtime.block_on(converse());
}

async fn converse() {
    let Ok(output) = Output::stdout() else {
        return;
    };
    if output
        .send(frames::HELLO, 1u16.to_le_bytes())
        .await
        .is_err()
    {
        return;
    }
    let Ok(input) = frames::stdin() else {
        let _ = output.send(frames::FAILED, [Failure::Setup as u8]).await;
        return;
    };
    let mut reader = input.frames;
    let closed = pipe_closed(input.eof);
    tokio::pin!(closed);
    let first = tokio::select! {
        () = &mut closed => return,
        frame = frames::next(&mut reader) => frame.and_then(Start::parse),
    };
    match first {
        Ok(start) => run(start, &mut reader, closed.as_mut(), &output).await,
        Err(error) => {
            let _ = failed(&output, error).await;
        }
    }
}

async fn pipe_closed(eof: oneshot::Receiver<()>) {
    // A malformed frame is delivered through the frame queue, not as EOF.
    if eof.await.is_err() {
        pending().await
    }
}

async fn failed(output: &Output, error: Failure) -> Result<(), Failure> {
    if error != Failure::Pipe {
        output.send(frames::FAILED, [error as u8]).await?;
    }
    Ok(())
}

async fn run(
    start: Start,
    input: &mut Frames,
    mut closed: Pin<&mut impl Future<Output = ()>>,
    output: &Output,
) {
    let until = time::sleep_until(start.until);
    tokio::pin!(until);
    let bound = async {
        tokio::select! {
            error = frames::unexpected(input) => Err(error),
            result = endpoint::bind(start.key, &start.relay, start.fetch.as_ref().map(|(addr, _)| addr)) => result,
        }
    };
    let endpoint = tokio::select! {
        () = &mut closed => return,
        () = &mut until => return,
        result = bound => match result {
            Ok(endpoint) => endpoint,
            Err(error) => {
                let _ = failed(output, error).await;
                return;
            }
        },
    };
    let mut incoming = transfer::IncomingPool::new(&endpoint);
    let transfer = async {
        match start.fetch {
            Some((addr, greeting)) => {
                transfer::fetch(&endpoint, addr, greeting, input, output).await
            }
            None => {
                let ready = tokio::select! {
                    error = frames::unexpected(input) => Err(error),
                    result = endpoint::ready(&endpoint, &start.relay) => result,
                };
                match ready {
                    Ok(body) => match output.send(frames::READY, body).await {
                        Ok(()) => transfer::serve(&mut incoming, input, output).await,
                        Err(error) => Err(error),
                    },
                    Err(error) => Err(error),
                }
            }
        }
    };
    let result = tokio::select! {
        () = &mut closed => Ok(()),
        () = &mut until => Ok(()),
        result = transfer => result,
    };
    incoming.stop().await;
    if let Err(error) = result {
        tokio::select! {
            () = &mut closed => {}
            () = &mut until => {}
            _ = failed(output, error) => {}
        }
    }
    let _ = time::timeout(Duration::from_millis(500), endpoint.close()).await;
}

#[cfg(test)]
mod tests;
