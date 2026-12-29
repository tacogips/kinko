use std::collections::BTreeSet;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::time::Duration;

use iroh::endpoint::{Builder, QuicTransportConfig, presets};
use iroh::{Endpoint, EndpointAddr, PublicKey, RelayMode, RelayUrl, SecretKey};
use tokio::time::Instant;

use crate::frames::{FETCH, Failure, Frame, SERVE};

pub const ALPN: &[u8] = b"kinko/sync/1";
const MAX_ADDRESSES: usize = 8;

#[derive(Clone)]
pub enum Relay {
    None,
    Default,
    Url(RelayUrl),
    Loopback,
}

impl Relay {
    fn loopback(&self) -> bool {
        matches!(self, Self::Loopback)
    }

    fn enabled(&self) -> bool {
        !matches!(self, Self::None | Self::Loopback)
    }

    fn mode(&self, ticket: Option<&RelayUrl>) -> RelayMode {
        let mode = match self {
            Self::None | Self::Loopback => return RelayMode::Disabled,
            Self::Default => RelayMode::Default,
            Self::Url(url) => RelayMode::custom([url.clone()]),
        };
        if let Some(url) = ticket {
            let map = mode.relay_map();
            map.extend(&RelayMode::custom([url.clone()]).relay_map());
            RelayMode::Custom(map)
        } else {
            mode
        }
    }
}

pub struct Start {
    pub key: SecretKey,
    pub relay: Relay,
    pub until: Instant,
    pub fetch: Option<(EndpointAddr, [u8; 32])>,
}

pub fn failsafe(received: Instant, millis: u32) -> Instant {
    received + Duration::from_millis(u64::from(millis)) + Duration::from_secs(30 * 60)
}

struct Body<'a>(&'a [u8]);

impl Body<'_> {
    fn take<const N: usize>(&mut self) -> Result<&[u8; N], Failure> {
        let (value, rest) = self.0.split_at_checked(N).ok_or(Failure::Protocol)?;
        self.0 = rest;
        Ok(value.try_into().unwrap())
    }

    fn byte(&mut self) -> Result<u8, Failure> {
        Ok(self.take::<1>()?[0])
    }

    fn url(&mut self) -> Result<Option<RelayUrl>, Failure> {
        let len = usize::from(self.byte()?);
        let (value, rest) = self.0.split_at_checked(len).ok_or(Failure::Protocol)?;
        self.0 = rest;
        if value.is_empty() {
            return Ok(None);
        }
        let value = std::str::from_utf8(value).map_err(|_| Failure::Protocol)?;
        if !value.starts_with("https://") {
            return Err(Failure::Protocol);
        }
        value.parse().map(Some).map_err(|_| Failure::Protocol)
    }

    fn addresses(&mut self, loopback: bool) -> Result<BTreeSet<SocketAddr>, Failure> {
        let count = usize::from(self.byte()?);
        if count > MAX_ADDRESSES {
            return Err(Failure::Protocol);
        }
        let mut addresses = BTreeSet::new();
        for _ in 0..count {
            let ip = match self.byte()? {
                4 => IpAddr::from(*self.take::<4>()?),
                6 => IpAddr::from(*self.take::<16>()?),
                _ => return Err(Failure::Protocol),
            };
            let address = SocketAddr::new(ip, u16::from_le_bytes(*self.take()?));
            if !usable(address, loopback) || !addresses.insert(address) {
                return Err(Failure::Protocol);
            }
        }
        Ok(addresses)
    }
}

impl Start {
    pub fn parse(frame: Frame) -> Result<Self, Failure> {
        if !matches!(frame.kind, SERVE | FETCH) {
            return Err(Failure::Protocol);
        }
        let mut body = Body(&frame.body);
        let key = SecretKey::from_bytes(body.take()?);
        let mode = body.byte()?;
        let relay = match (mode, body.url()?) {
            (0, None) => Relay::None,
            (1, None) => Relay::Default,
            (2, Some(url)) if url.as_str().len() <= 255 => Relay::Url(url),
            (3, None) => Relay::Loopback,
            _ => return Err(Failure::Protocol),
        };
        let until = failsafe(frame.received, u32::from_le_bytes(*body.take()?));
        let mut fetch = None;
        if frame.kind == FETCH {
            let id = PublicKey::from_bytes(body.take()?).map_err(|_| Failure::Protocol)?;
            let send_id = *body.take()?;
            let url = body.url()?;
            let ips = body.addresses(relay.loopback())?;
            if url.is_none() && ips.is_empty() {
                return Err(Failure::Protocol);
            }
            let mut addr = EndpointAddr::new(id);
            if relay.enabled()
                && let Some(url) = url
            {
                addr = addr.with_relay_url(url);
            }
            for ip in ips {
                addr = addr.with_ip_addr(ip);
            }
            fetch = Some((addr, send_id));
        }
        if !body.0.is_empty() {
            return Err(Failure::Protocol);
        }
        Ok(Self {
            key,
            relay,
            until,
            fetch,
        })
    }
}

pub fn builder(key: SecretKey, listening: bool) -> Builder {
    let transport = QuicTransportConfig::builder()
        .max_concurrent_bidi_streams(u32::from(listening).into())
        .max_concurrent_uni_streams(0u32.into())
        .max_idle_timeout(Some(Duration::from_secs(10).try_into().unwrap()))
        .keep_alive_interval(Duration::from_secs(3))
        .build();
    let alpns = if listening {
        vec![ALPN.to_vec()]
    } else {
        vec![]
    };
    Endpoint::builder(presets::Minimal)
        .secret_key(key)
        .alpns(alpns)
        .keylog(false)
        .max_tls_tickets(0)
        .transport_config(transport)
}

pub async fn bind(
    key: SecretKey,
    relay: &Relay,
    fetch: Option<&EndpointAddr>,
) -> Result<Endpoint, Failure> {
    let ticket = fetch.and_then(|addr| addr.relay_urls().next());
    let mut config = builder(key, fetch.is_none()).relay_mode(relay.mode(ticket));
    if relay.loopback() {
        config = config
            .clear_ip_transports()
            .bind_addr((Ipv4Addr::LOCALHOST, 0))
            .map_err(|_| Failure::Setup)?;
    }
    config.bind().await.map_err(|_| Failure::Setup)
}

fn usable(addr: SocketAddr, loopback: bool) -> bool {
    if addr.port() == 0 || addr.ip().is_loopback() != loopback {
        return false;
    }
    match addr.ip() {
        IpAddr::V4(ip) => !ip.is_unspecified() && !ip.is_multicast() && !ip.is_broadcast(),
        IpAddr::V6(ip) => {
            !ip.is_unspecified()
                && !ip.is_multicast()
                && !ip.is_unicast_link_local()
                && ip.to_ipv4_mapped().is_none()
        }
    }
}

fn choose(addresses: impl IntoIterator<Item = SocketAddr>, loopback: bool) -> Vec<SocketAddr> {
    let mut groups = [const { BTreeSet::new() }; 4];
    for addr in addresses {
        let addr = SocketAddr::new(addr.ip().to_canonical(), addr.port());
        if !usable(addr, loopback) {
            continue;
        }
        let group = match addr.ip() {
            IpAddr::V4(ip) => usize::from(ip.is_private() || ip.is_link_local()),
            IpAddr::V6(ip) => 2 + usize::from(ip.is_unique_local()),
        };
        groups[group].insert(addr);
    }
    let mut result = Vec::with_capacity(MAX_ADDRESSES);
    while result.len() < MAX_ADDRESSES {
        let before = result.len();
        for group in &mut groups {
            if let Some(addr) = group.pop_first() {
                result.push(addr);
                if result.len() == MAX_ADDRESSES {
                    break;
                }
            }
        }
        if result.len() == before {
            break;
        }
    }
    result
}

pub async fn ready(endpoint: &Endpoint, mode: &Relay) -> Result<Vec<u8>, Failure> {
    let online = mode.enabled()
        && tokio::time::timeout(Duration::from_secs(10), endpoint.online())
            .await
            .is_ok();
    let address = endpoint.addr();
    let relay = address
        .relay_urls()
        .next()
        .filter(|url| online && url.as_str().len() <= 255);
    let addresses = choose(address.ip_addrs().copied(), mode.loopback());
    if relay.is_none() && addresses.is_empty() {
        return Err(Failure::Setup);
    }
    let mut body = Vec::new();
    let url = relay.map_or("", |url| url.as_str());
    body.push(url.len() as u8);
    body.extend_from_slice(url.as_bytes());
    body.push(addresses.len() as u8);
    for addr in addresses {
        match addr.ip() {
            IpAddr::V4(ip) => {
                body.push(4);
                body.extend_from_slice(&ip.octets());
            }
            IpAddr::V6(ip) => {
                body.push(6);
                body.extend_from_slice(&ip.octets());
            }
        }
        body.extend_from_slice(&addr.port().to_le_bytes());
    }
    Ok(body)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn addr(text: &str) -> SocketAddr {
        text.parse().unwrap()
    }

    #[test]
    fn finds_addresses_across_groups_and_filters_unusable() {
        let public = addr("203.0.113.20:31");
        let local = addr("192.168.1.20:31");
        let containers = (1..=20).map(|n| SocketAddr::from(([172, 17, n, 1], 31)));
        let selected = choose(containers.chain([public, local]), false);
        assert_eq!(selected.len(), 8);
        assert_eq!(selected[0], public);
        // The local address gets an independent turn when the other network
        // supplies addresses from the public group.
        let public_networks = (1..=20).map(|n| SocketAddr::from(([198, 18, n, 1], 31)));
        assert_eq!(choose(public_networks.chain([local]), false)[1], local);

        let v6s = (1..=12).map(|n| addr(&format!("[2001:db8::{n}]:31")));
        assert_eq!(choose(v6s.chain([local]), false)[0], local);
        let bad = [
            addr("0.0.0.0:1"),
            addr("224.1.1.1:1"),
            addr("255.255.255.255:1"),
            addr("[ff02::1]:1"),
            addr("[fe80::1]:1"),
            addr("[::]:1"),
            addr("1.1.1.1:0"),
            addr("127.0.0.1:1"),
        ];
        assert!(choose(bad, false).is_empty());
        assert_eq!(choose(bad, true), [addr("127.0.0.1:1")]);
        assert_eq!(
            choose([public, addr("[::ffff:203.0.113.20]:31"), public], false),
            [public]
        );
        assert!(choose([], false).is_empty());
    }

    #[test]
    fn own_lifetime_includes_grace_and_does_not_overflow_u32() {
        let start = Instant::now();
        assert_eq!(failsafe(start, 1) - start, Duration::from_millis(1_800_001));
        assert_eq!(
            failsafe(start, u32::MAX) - start,
            Duration::from_millis(1_800_000 + u64::from(u32::MAX))
        );
    }
}
