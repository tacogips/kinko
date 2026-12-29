#![forbid(unsafe_code)]

use std::io::{Read, Write};
use std::process::{Command, Stdio};

const HELLO: [u8; 7] = [1, 2, 0, 0, 0, 1, 0];

fn helper() -> Command {
    let mut runner = Command::new(env!("CARGO_BIN_EXE_kinko-iroh"));
    runner.env_clear();
    runner
}

#[test]
fn hello_is_first_even_on_eof_or_invalid_frame() {
    let output = helper().stdin(Stdio::null()).output().unwrap();
    assert!(output.status.success());
    assert_eq!(output.stdout, HELLO);
    assert!(output.stderr.is_empty());

    let mut child = helper()
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let mut receive = child.stdout.take().unwrap();
    let mut hello = [0; 7];
    receive.read_exact(&mut hello).unwrap();
    assert_eq!(hello, HELLO);
    child
        .stdin
        .as_mut()
        .unwrap()
        .write_all(&[0xff, 0, 0, 0, 0])
        .unwrap();
    let mut after = Vec::new();
    receive.read_to_end(&mut after).unwrap();
    let result = child.wait_with_output().unwrap();
    assert!(result.status.success());
    assert!(result.stderr.is_empty());
    assert_eq!(after, [0x0f, 1, 0, 0, 0, 5]);
}

struct Process {
    child: std::process::Child,
    input: std::process::ChildStdin,
    output: std::process::ChildStdout,
}

impl Process {
    fn new() -> Self {
        let mut child = helper()
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap();
        let input = child.stdin.take().unwrap();
        let output = child.stdout.take().unwrap();
        let mut process = Self {
            child,
            input,
            output,
        };
        assert_eq!(process.receive(), (1, vec![1, 0]));
        process
    }

    fn receive(&mut self) -> (u8, Vec<u8>) {
        let mut head = [0; 5];
        self.output.read_exact(&mut head).unwrap();
        let len = u32::from_le_bytes(head[1..].try_into().unwrap()) as usize;
        assert!(len <= 65_536);
        let mut body = vec![0; len];
        self.output.read_exact(&mut body).unwrap();
        (head[0], body)
    }

    fn send(&mut self, kind: u8, body: &[u8]) {
        self.input.write_all(&[kind]).unwrap();
        self.input
            .write_all(&(body.len() as u32).to_le_bytes())
            .unwrap();
        self.input.write_all(body).unwrap();
    }

    fn exit(&mut self) {
        let mut tail = Vec::new();
        self.output.read_to_end(&mut tail).unwrap();
        assert!(tail.is_empty());
        assert!(self.child.wait().unwrap().success());
        self.child
            .stderr
            .take()
            .unwrap()
            .read_to_end(&mut tail)
            .unwrap();
        assert!(tail.is_empty());
    }

    fn kill(&mut self) {
        self.child.kill().unwrap();
        assert!(!self.child.wait().unwrap().success());
    }
}

impl Drop for Process {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn start(seed: u8) -> Vec<u8> {
    let mut command = vec![seed; 32];
    command.extend_from_slice(&[3, 0]); // Loopback, no relay URL.
    command.extend_from_slice(&1u32.to_le_bytes());
    command
}

fn serve() -> (Process, Vec<u8>) {
    let mut process = Process::new();
    process.send(0x41, &start(1));
    let (kind, ready) = process.receive();
    assert_eq!(kind, 0x02);
    assert_eq!(&ready[..7], &[0, 1, 4, 127, 0, 0, 1]);
    let mut ticket = iroh::SecretKey::from_bytes(&[1; 32])
        .public()
        .as_bytes()
        .to_vec();
    ticket.extend_from_slice(&[17; 32]);
    ticket.extend_from_slice(&ready);
    (process, ticket)
}

fn fetch(seed: u8, ticket: &[u8]) -> (Process, (u8, Vec<u8>)) {
    let mut process = Process::new();
    let mut command = start(seed);
    command.extend_from_slice(ticket);
    process.send(0x42, &command);
    let response = process.receive();
    (process, response)
}

#[test]
fn sender_process_loss_after_end_still_completes_accepted_payload() {
    let (mut sender, ticket) = serve();
    let (mut receiver, connected) = fetch(2, &ticket);
    assert_eq!(connected, (0x04, ticket[..32].to_vec()));
    let (kind, peer) = sender.receive();
    assert_eq!(kind, 0x03);
    sender.send(0x44, &peer[..4]);
    sender.send(0x45, b"accepted data");
    sender.send(0x46, &[]);

    let mut content = Vec::new();
    loop {
        let (kind, body) = receiver.receive();
        if kind == 0x06 {
            assert!(body.is_empty());
            break;
        }
        assert_eq!(kind, 0x05);
        content.extend_from_slice(&body);
    }
    assert_eq!(content, b"accepted data");
    sender.kill();
    receiver.send(0x47, &[]);
    assert_eq!(receiver.receive(), (0x07, Vec::new()));
    receiver.exit();
}

#[test]
fn idle_loss_of_reported_receiver_reclaims_one_of_eight_slots() {
    use std::time::{Duration, Instant};

    let (mut sender, ticket) = serve();
    let (mut first, connected) = fetch(2, &ticket);
    assert_eq!(connected.0, 0x04);
    let (kind, reported) = sender.receive();
    assert_eq!(kind, 0x03);
    let mut held = Vec::new();
    for seed in 3..10 {
        let (process, connected) = fetch(seed, &ticket);
        assert_eq!(connected.0, 0x04);
        held.push(process);
    }
    let (mut refused, response) = fetch(10, &ticket);
    assert_eq!(response, (0x0f, vec![2]));
    refused.exit();

    first.kill();
    let until = Instant::now() + Duration::from_secs(16);
    let mut replacement = loop {
        let (mut process, response) = fetch(10, &ticket);
        if response.0 == 0x04 {
            break process;
        }
        assert_eq!(response, (0x0f, vec![2]));
        process.exit();
        assert!(
            Instant::now() < until,
            "slot was not reclaimed after idle loss"
        );
        std::thread::sleep(Duration::from_millis(250));
    };
    sender.send(0x43, &reported[..4]);
    for _ in 0..8 {
        let (kind, peer) = sender.receive();
        assert_eq!(kind, 0x03);
        assert_ne!(&peer[4..36], &reported[4..36]);
        sender.send(0x43, &peer[..4]);
    }
    assert_eq!(replacement.receive(), (0x0f, vec![3]));
    replacement.exit();
    for process in &mut held {
        assert_eq!(process.receive(), (0x0f, vec![3]));
        process.exit();
    }
}
