use std::net::{Ipv4Addr, SocketAddr};
use std::time::Duration;

use iroh::endpoint::{Connection, ConnectionError, RecvStream, SendStream};
use iroh::{Endpoint, EndpointAddr, RelayMode, SecretKey};
use tokio::sync::{mpsc, oneshot};
use tokio::task::JoinHandle;
use tokio::time::{self, Instant};
use zeroize::Zeroizing;

use super::{endpoint, frames, pipe_closed, run, transfer};
use endpoint::{ALPN, Relay, Start};
use frames::{Failure, Frame, Output};

const GREETING: [u8; 32] = [13; 32];
const TEST_TIMEOUT: Duration = Duration::from_secs(15);

fn key(n: u8) -> SecretKey {
    SecretKey::from_bytes(&[n; 32])
}

fn frame(kind: u8, body: impl Into<Vec<u8>>) -> Frame {
    Frame {
        kind,
        body: Zeroizing::new(body.into()),
        received: Instant::now(),
    }
}

struct Session {
    input: mpsc::Sender<Result<Frame, Failure>>,
    frames: mpsc::Receiver<Frame>,
    task: JoinHandle<()>,
    eof: oneshot::Sender<()>,
}

impl Session {
    fn spawn(key: SecretKey, millis: u32, fetch: Option<(EndpointAddr, [u8; 32])>) -> Self {
        let (input, mut reader) = mpsc::channel(16);
        let (output, frames) = Output::channel();
        let (eof, closed) = oneshot::channel();
        let start = Start {
            key,
            relay: Relay::Loopback,
            until: endpoint::failsafe(Instant::now(), millis),
            fetch,
        };
        let task = tokio::spawn(async move {
            let closed = pipe_closed(closed);
            tokio::pin!(closed);
            run(start, &mut reader, closed, &output).await;
        });
        Self {
            input,
            frames,
            task,
            eof,
        }
    }

    async fn send(&self, kind: u8, body: impl Into<Vec<u8>>) {
        assert!(self.input.send(Ok(frame(kind, body))).await.is_ok());
    }

    async fn expect(&mut self, kind: u8) -> Frame {
        let next = time::timeout(TEST_TIMEOUT, self.frames.recv())
            .await
            .unwrap()
            .expect("helper ended before the expected frame");
        assert_eq!(next.kind, kind);
        next
    }

    async fn wait(self) {
        time::timeout(TEST_TIMEOUT, self.task)
            .await
            .unwrap()
            .unwrap();
    }

    async fn ready(&mut self, key: &SecretKey) -> EndpointAddr {
        let ready = self.expect(frames::READY).await;
        assert_eq!(&ready.body[..3], &[0, 1, 4]);
        assert_eq!(ready.body.len(), 9);
        let ip: [u8; 4] = ready.body[3..7].try_into().unwrap();
        assert_eq!(ip, Ipv4Addr::LOCALHOST.octets());
        let port = u16::from_le_bytes(ready.body[7..9].try_into().unwrap());
        EndpointAddr::new(key.public()).with_ip_addr(SocketAddr::from((ip, port)))
    }

    async fn peer(&mut self, key: &SecretKey) -> [u8; 4] {
        let peer = self.expect(frames::PEER).await;
        assert_eq!(&peer.body[4..36], key.public().as_bytes());
        assert_eq!(&peer.body[36..], &GREETING);
        peer.body[..4].try_into().unwrap()
    }

    async fn failure(&mut self, reason: Failure) {
        let failure = self.expect(frames::FAILED).await;
        assert_eq!(failure.body.as_slice(), &[reason as u8]);
    }
}

async fn direct(key: SecretKey, server: bool) -> Endpoint {
    endpoint::builder(key, server)
        .relay_mode(RelayMode::Disabled)
        .clear_ip_transports()
        .bind_addr((Ipv4Addr::LOCALHOST, 0))
        .unwrap()
        .bind()
        .await
        .unwrap()
}

async fn connect(client: &Endpoint, target: &EndpointAddr) -> Connection {
    time::timeout(TEST_TIMEOUT, client.connect(target.clone(), ALPN))
        .await
        .unwrap()
        .unwrap()
}

async fn greet(conn: &Connection) -> (SendStream, RecvStream) {
    let (mut writer, reader) = conn.open_bi().await.unwrap();
    writer.write_all(&GREETING).await.unwrap();
    (writer, reader)
}

async fn remote_close(conn: &Connection, code: u32) {
    let closed = time::timeout(TEST_TIMEOUT, conn.closed()).await.unwrap();
    let ConnectionError::ApplicationClosed(close) = closed else {
        panic!("expected an application close, got {closed:?}");
    };
    assert_eq!(close.error_code, code.into());
    assert!(close.reason.is_empty());
}

#[tokio::test]
async fn refuses_open_and_closed_reports_then_releases_only_one() {
    let sender_key = key(1);
    let mut sender = Session::spawn(sender_key.clone(), 1, None);
    let addr = sender.ready(&sender_key).await;
    // The 1 ms command timeout belongs to kinko.
    time::sleep(Duration::from_secs(2)).await;

    let client_a = direct(key(2), false).await;
    let a = connect(&client_a, &addr).await;
    let _a_stream = greet(&a).await;
    let a_number = sender.peer(&key(2)).await;

    let client_b = direct(key(3), false).await;
    let b = connect(&client_b, &addr).await;
    let _b_stream = greet(&b).await;
    // No report can overtake the pending question.
    assert!(
        time::timeout(Duration::from_millis(60), sender.frames.recv())
            .await
            .is_err()
    );
    a.close(0u32.into(), b"");
    time::sleep(Duration::from_millis(60)).await;
    sender.send(frames::REFUSE, a_number).await;

    let b_number = sender.peer(&key(3)).await;
    sender.send(frames::REFUSE, b_number).await;
    remote_close(&b, 1).await;

    let c = connect(&client_a, &addr).await;
    let (mut confirms, mut content) = greet(&c).await;
    let c_number = sender.peer(&key(2)).await;
    let d = connect(&client_b, &addr).await;
    let _d_stream = greet(&d).await;
    sender.send(frames::RELEASE, c_number).await;
    remote_close(&d, 1).await;
    sender.send(frames::SEND_CONTENT, b"one".to_vec()).await;
    sender.send(frames::SEND_CONTENT, b"two".to_vec()).await;
    sender.send(frames::SEND_END, []).await;
    assert_eq!(content.read_to_end(6).await.unwrap(), b"onetwo");
    confirms.write_all(&[1]).await.unwrap();
    confirms.finish().unwrap();
    remote_close(&c, 0).await;
    sender.expect(frames::DONE).await;
    sender.wait().await;
}

#[tokio::test]
async fn releasing_a_closed_report_ends_the_send_and_closes_others() {
    let mut sender = Session::spawn(key(1), 300, None);
    let addr = sender.ready(&key(1)).await;
    let client_a = direct(key(2), false).await;
    let a = connect(&client_a, &addr).await;
    let _a_stream = greet(&a).await;
    let number = sender.peer(&key(2)).await;

    let client_b = direct(key(3), false).await;
    let b = connect(&client_b, &addr).await;
    let _b_stream = greet(&b).await;

    a.close(0u32.into(), b"");
    // The client endpoint drains the connection close before returning.
    client_a.close().await;
    sender.send(frames::RELEASE, number).await;
    sender.failure(Failure::Lost).await;
    remote_close(&b, 1).await;
    sender.wait().await;
}

#[tokio::test]
async fn wrong_number_or_answer_without_a_question_fails() {
    for reported in [false, true] {
        let mut sender = Session::spawn(key(1), 300, None);
        let addr = sender.ready(&key(1)).await;
        let client = direct(key(2), false).await;
        let witness = if reported {
            let conn = connect(&client, &addr).await;
            let stream = greet(&conn).await;
            let number = sender.peer(&key(2)).await;
            assert_ne!(number, [0; 4]);
            Some((conn, stream))
        } else {
            None
        };
        sender.send(frames::RELEASE, [0; 4]).await;
        sender.failure(Failure::Protocol).await;
        if let Some((conn, _stream)) = witness {
            remote_close(&conn, 1).await;
        }
        sender.wait().await;
    }
}

#[tokio::test]
async fn queued_close_is_dropped_and_ninth_connection_is_unreachable() {
    let mut sender = Session::spawn(key(1), 1_000, None);
    let addr = sender.ready(&key(1)).await;
    let client = direct(key(2), false).await;
    let first = connect(&client, &addr).await;
    let _first_stream = greet(&first).await;
    let first_number = sender.peer(&key(2)).await;

    let mut queued = Vec::new();
    for n in 3..10 {
        let endpoint = direct(key(n), false).await;
        let conn = connect(&endpoint, &addr).await;
        let stream = greet(&conn).await;
        queued.push((n, endpoint, conn, stream));
    }
    let mut ninth = Session::spawn(key(10), 1_000, Some((addr.clone(), GREETING)));
    ninth.failure(Failure::Unreachable).await;
    ninth.wait().await;
    assert!(sender.frames.try_recv().is_err());

    let (_, endpoint, closed, _stream) = queued.remove(0);
    closed.close(0u32.into(), b"");
    endpoint.close().await;
    let replacement = direct(key(10), false).await;
    let replacement_conn = connect(&replacement, &addr).await;
    let _replacement_stream = greet(&replacement_conn).await;
    sender.send(frames::REFUSE, first_number).await;
    remote_close(&first, 1).await;
    let after_refusal = direct(key(11), false).await;
    let after_refusal_conn = connect(&after_refusal, &addr).await;
    let _after_refusal_stream = greet(&after_refusal_conn).await;
    let mut seen = Vec::new();
    for _ in 0..8 {
        let peer = sender.expect(frames::PEER).await;
        let id = &peer.body[4..36];
        let matched = (4..=11)
            .find(|n| key(*n).public().as_bytes() == id)
            .unwrap();
        assert!(!seen.contains(&matched));
        seen.push(matched);
        sender.send(frames::REFUSE, peer.body[..4].to_vec()).await;
    }
    remote_close(&replacement_conn, 1).await;
    assert!(sender.frames.try_recv().is_err());
    assert!(sender.eof.send(()).is_ok());
    time::timeout(Duration::from_secs(1), sender.task)
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn greeting_error_and_deadline_free_slots() {
    let mut sender = Session::spawn(key(1), 1_000, None);
    let addr = sender.ready(&key(1)).await;
    let wrong_alpn = direct(key(11), false).await;
    assert!(
        time::timeout(
            TEST_TIMEOUT,
            wrong_alpn.connect(addr.clone(), b"wrong-alpn")
        )
        .await
        .unwrap()
        .is_err()
    );
    let mut held = Vec::new();
    for n in 2..10 {
        let client = direct(key(n), false).await;
        let conn = connect(&client, &addr).await;
        held.push((client, conn));
    }
    let next = direct(key(10), false).await;
    assert!(
        time::timeout(TEST_TIMEOUT, next.connect(addr.clone(), ALPN))
            .await
            .unwrap()
            .is_err()
    );
    let (mut short, _) = held[0].1.open_bi().await.unwrap();
    short.write_all(&[1]).await.unwrap();
    short.finish().unwrap();
    remote_close(&held[0].1, 1).await;
    let replacement = connect(&next, &addr).await;
    let _stream = greet(&replacement).await;
    let number = sender.peer(&key(10)).await;

    for (_, conn) in &held[1..] {
        remote_close(conn, 1).await;
    }
    let after_deadline = direct(key(11), false).await;
    let conn = connect(&after_deadline, &addr).await;
    let _stream2 = greet(&conn).await;
    sender.send(frames::REFUSE, number).await;
    let number = sender.peer(&key(11)).await;
    sender.send(frames::REFUSE, number).await;
    remote_close(&conn, 1).await;
    assert!(sender.eof.send(()).is_ok());
    time::timeout(Duration::from_secs(1), sender.task)
        .await
        .unwrap()
        .unwrap();
}

#[derive(Clone, Copy)]
enum AfterAccept {
    Normal,
    Vanish,
    NeverClose,
}

async fn receiver_after_accept(case: AfterAccept) {
    let source = direct(key(1), true).await;
    let addr = source.addr();
    let mut receiver = Session::spawn(key(2), 1, Some((addr, GREETING)));
    // The receiver's 1 ms command timeout must not stop the handshake or greeting.
    if matches!(case, AfterAccept::Normal) {
        time::sleep(Duration::from_secs(2)).await;
    }
    let request = time::timeout(TEST_TIMEOUT, source.accept())
        .await
        .unwrap()
        .unwrap();
    let conn = request.await.unwrap();
    let (mut out, mut confirms) = conn.accept_bi().await.unwrap();
    let mut greeting = [0; 32];
    confirms.read_exact(&mut greeting).await.unwrap();
    assert_eq!(greeting, GREETING);
    assert_eq!(
        receiver.expect(frames::CONNECTED).await.body.as_slice(),
        key(1).public().as_bytes()
    );
    out.write_all(b"payload").await.unwrap();
    out.finish().unwrap();
    let mut payload = Vec::new();
    loop {
        let next = time::timeout(TEST_TIMEOUT, receiver.frames.recv())
            .await
            .unwrap()
            .unwrap();
        if next.kind == frames::END {
            break;
        }
        assert_eq!(next.kind, frames::CONTENT);
        payload.extend_from_slice(&next.body);
    }
    assert_eq!(payload, b"payload");

    if matches!(case, AfterAccept::Vanish) {
        conn.close(9u32.into(), b"");
        source.close().await;
    }
    let start = Instant::now();
    receiver.send(frames::ACCEPT, []).await;
    if matches!(case, AfterAccept::Normal | AfterAccept::NeverClose) {
        assert_eq!(confirms.read_to_end(1).await.unwrap(), &[1]);
        if matches!(case, AfterAccept::Normal) {
            conn.close(0u32.into(), b"");
        }
    }
    time::timeout(Duration::from_millis(3_500), receiver.expect(frames::DONE))
        .await
        .unwrap();
    if matches!(case, AfterAccept::NeverClose) {
        assert!(start.elapsed() >= Duration::from_secs(3));
    }
    receiver.wait().await;
}

#[tokio::test]
async fn done_after_accept_with_close_zero() {
    receiver_after_accept(AfterAccept::Normal).await;
}

#[tokio::test]
async fn done_after_accept_if_sender_vanishes() {
    receiver_after_accept(AfterAccept::Vanish).await;
}

#[tokio::test]
async fn done_after_accept_if_sender_never_closes() {
    receiver_after_accept(AfterAccept::NeverClose).await;
}

#[tokio::test]
async fn refusal_is_code_three_from_an_authenticated_connection() {
    let mut sender = Session::spawn(key(1), 1, None);
    let addr = sender.ready(&key(1)).await;
    let mut receiver = Session::spawn(key(2), 1, Some((addr, GREETING)));
    let number = sender.peer(&key(2)).await;
    receiver.expect(frames::CONNECTED).await;
    sender.send(frames::REFUSE, number).await;
    receiver.failure(Failure::Refused).await;
    receiver.wait().await;
    assert!(sender.eof.send(()).is_ok());
    time::timeout(Duration::from_secs(1), sender.task)
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn relay_only_transfer_uses_local_server_and_real_peer_keys() {
    use iroh::tls::CaTlsConfig;

    let (map, url, _relay) = iroh::test_utils::run_relay_server().await.unwrap();
    let bind = |n, server| {
        endpoint::builder(key(n), server)
            .relay_mode(RelayMode::Custom(map.clone()))
            .clear_ip_transports()
            .ca_tls_config(CaTlsConfig::insecure_skip_verify())
            .bind()
    };
    let source = bind(1, true).await.unwrap();
    let receiver = bind(2, false).await.unwrap();
    time::timeout(TEST_TIMEOUT, source.online()).await.unwrap();
    let addr = EndpointAddr::new(key(1).public()).with_relay_url(url);
    assert!(source.addr().ip_addrs().next().is_none());
    assert!(receiver.addr().ip_addrs().next().is_none());

    let (to_source, mut source_input) = mpsc::channel(16);
    let (source_output, mut from_source) = Output::channel();
    let (to_receiver, mut receiver_input) = mpsc::channel(16);
    let (receiver_output, mut from_receiver) = Output::channel();
    let mut incoming = transfer::IncomingPool::new(&source);
    let send = transfer::serve(&mut incoming, &mut source_input, &source_output);
    let fetch = transfer::fetch(
        &receiver,
        addr,
        GREETING,
        &mut receiver_input,
        &receiver_output,
    );
    let dialogue = async {
        let peer = from_source.recv().await.unwrap();
        assert_eq!(peer.kind, frames::PEER);
        assert_eq!(&peer.body[4..36], key(2).public().as_bytes());
        assert_eq!(&peer.body[36..], &GREETING);
        let connected = from_receiver.recv().await.unwrap();
        assert_eq!(connected.kind, frames::CONNECTED);
        assert_eq!(connected.body.as_slice(), key(1).public().as_bytes());
        for request in [
            frame(frames::RELEASE, peer.body[..4].to_vec()),
            frame(frames::SEND_CONTENT, b"local relay".to_vec()),
            frame(frames::SEND_END, []),
        ] {
            assert!(to_source.send(Ok(request)).await.is_ok());
        }
        let mut content = Vec::new();
        loop {
            let next = from_receiver.recv().await.unwrap();
            if next.kind == frames::END {
                break;
            }
            assert_eq!(next.kind, frames::CONTENT);
            content.extend_from_slice(&next.body);
        }
        assert_eq!(content, b"local relay");
        assert!(
            to_receiver
                .send(Ok(frame(frames::ACCEPT, [])))
                .await
                .is_ok()
        );
        assert_eq!(from_source.recv().await.unwrap().kind, frames::DONE);
        assert_eq!(from_receiver.recv().await.unwrap().kind, frames::DONE);
    };
    let (sent, received, ()) =
        time::timeout(TEST_TIMEOUT, async { tokio::join!(send, fetch, dialogue) })
            .await
            .unwrap();
    assert_eq!(sent, Ok(()));
    assert_eq!(received, Ok(()));
    tokio::join!(source.close(), receiver.close());
}

#[tokio::test]
async fn closing_parent_pipe_refuses_reported_and_greeting_connections() {
    let mut sender = Session::spawn(key(1), 1_000, None);
    let addr = sender.ready(&key(1)).await;
    let one = direct(key(2), false).await;
    let reported = connect(&one, &addr).await;
    let _reported_stream = greet(&reported).await;
    sender.peer(&key(2)).await;

    let two = direct(key(3), false).await;
    let greeting = connect(&two, &addr).await;
    let (mut partial, _other) = greeting.open_bi().await.unwrap();
    partial.write_all(&[1]).await.unwrap();

    assert!(sender.eof.send(()).is_ok());
    tokio::join!(remote_close(&reported, 1), remote_close(&greeting, 1));
    time::timeout(Duration::from_secs(1), sender.task)
        .await
        .unwrap()
        .unwrap();
    assert!(sender.frames.recv().await.is_none());
}
