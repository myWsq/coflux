//! Notices that the network under this process may have changed, so the server connection is checked
//! at once instead of after its idle timeout.
//!
//! A TCP connection learns nothing when its interface loses its address or the machine sleeps: it
//! stays open and silent. Waiting for the idle watchdog left a Mac that had joined another Wi-Fi
//! offline for 70 to 80 seconds. Both events are seen by polling, which needs no platform API: the
//! set of local addresses changes, or the wall clock runs ahead of the monotonic one, which stands
//! still during sleep.

use std::collections::BTreeSet;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::time::{Duration, Instant, SystemTime};

use tokio::sync::watch;

const POLL: Duration = Duration::from_secs(1);
/// Far above scheduling delays and clock corrections. A false alarm costs one ping.
const SLEEP_GAP: Duration = Duration::from_secs(5);
/// How long the server has to answer after a change. A live connection answers within a round trip;
/// the rest is room for a Wi-Fi that is still associating.
const CHANGE_GRACE: Duration = Duration::from_secs(5);

/// Reports every possible change of network. A change that happens while nobody waits is kept.
pub struct NetWatch {
    addresses: watch::Receiver<BTreeSet<IpAddr>>,
}

impl NetWatch {
    /// Must be called inside a tokio runtime.
    pub fn start() -> Self {
        let first = local_addresses().unwrap_or_default();
        let (tx, addresses) = watch::channel(first.clone());
        tokio::spawn(async move {
            let mut detector = Detector { addresses: first, wall: SystemTime::now(), monotonic: Instant::now() };
            while !tx.is_closed() {
                tokio::time::sleep(POLL).await;
                if detector.observe(local_addresses(), SystemTime::now(), Instant::now()) {
                    tx.send_replace(detector.addresses.clone());
                }
            }
        });
        Self { addresses }
    }

    pub async fn changed(&mut self) {
        if self.addresses.changed().await.is_err() {
            std::future::pending::<()>().await;
        }
    }

    /// Whether this machine no longer has `ip`: a connection made from it is dead for certain.
    pub fn lost(&self, ip: IpAddr) -> bool {
        is_watched(ip) && !self.addresses.borrow().contains(&ip)
    }
}

struct Detector {
    addresses: BTreeSet<IpAddr>,
    wall: SystemTime,
    monotonic: Instant,
}

impl Detector {
    /// `addresses` is `None` when they could not be read, which says nothing about a change.
    fn observe(&mut self, addresses: Option<BTreeSet<IpAddr>>, wall: SystemTime, monotonic: Instant) -> bool {
        let by_wall = wall.duration_since(self.wall).unwrap_or_default();
        let slept = by_wall.saturating_sub(monotonic.duration_since(self.monotonic)) >= SLEEP_GAP;
        self.wall = wall;
        self.monotonic = monotonic;
        let moved = addresses.is_some_and(|now| {
            let moved = now != self.addresses;
            self.addresses = now;
            moved
        });
        slept || moved
    }
}

/// Link-local IPv6 is left out: macOS keeps rotating it on interfaces that carry no traffic of ours.
fn is_watched(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(_) => true,
        IpAddr::V6(ip) => ip.segments()[0] & 0xffc0 != 0xfe80,
    }
}

fn local_addresses() -> Option<BTreeSet<IpAddr>> {
    let mut head: *mut libc::ifaddrs = std::ptr::null_mut();
    // SAFETY: getifaddrs fills `head` with a list that stays valid until freeifaddrs.
    if unsafe { libc::getifaddrs(&mut head) } != 0 {
        return None;
    }
    let mut addresses = BTreeSet::new();
    let mut next = head;
    while !next.is_null() {
        // SAFETY: `next` is a node of the list; ifa_addr may be null, and its family says which
        // sockaddr it points to. The reads are unaligned because nothing promises an alignment.
        unsafe {
            let entry = &*next;
            if !entry.ifa_addr.is_null() {
                let ip = match i32::from((*entry.ifa_addr).sa_family) {
                    libc::AF_INET => {
                        let address = entry.ifa_addr.cast::<libc::sockaddr_in>().read_unaligned();
                        Some(IpAddr::V4(Ipv4Addr::from(u32::from_be(address.sin_addr.s_addr))))
                    }
                    libc::AF_INET6 => {
                        let address = entry.ifa_addr.cast::<libc::sockaddr_in6>().read_unaligned();
                        Some(IpAddr::V6(Ipv6Addr::from(address.sin6_addr.s6_addr)))
                    }
                    _ => None,
                };
                addresses.extend(ip.filter(|ip| is_watched(*ip)));
            }
            next = entry.ifa_next;
        }
    }
    // SAFETY: `head` came from getifaddrs and is freed once.
    unsafe { libc::freeifaddrs(head) };
    Some(addresses)
}

#[derive(Debug, PartialEq)]
pub enum Check {
    Wait,
    Ping,
    Dead,
}

/// Whether the server connection still answers. Any inbound frame proves it does, not only a pong.
pub struct Liveness {
    idle_ping: Duration,
    idle_grace: Duration,
    last_inbound: Instant,
    /// Set while a ping is unanswered.
    deadline: Option<Instant>,
}

impl Liveness {
    pub fn new(idle_ping: Duration, idle_grace: Duration, now: Instant) -> Self {
        Self { idle_ping, idle_grace, last_inbound: now, deadline: None }
    }

    pub fn inbound(&mut self, now: Instant) {
        self.last_inbound = now;
        self.deadline = None;
    }

    pub fn check(&mut self, now: Instant) -> Check {
        match self.deadline {
            Some(deadline) if now >= deadline => Check::Dead,
            Some(_) => Check::Wait,
            None if now.duration_since(self.last_inbound) >= self.idle_ping => {
                self.deadline = Some(now + self.idle_grace);
                Check::Ping
            }
            None => Check::Wait,
        }
    }

    /// The caller pings now. Further changes never extend the wait for an answer.
    pub fn network_changed(&mut self, now: Instant) {
        let deadline = now + self.idle_grace.min(CHANGE_GRACE);
        self.deadline = Some(self.deadline.map_or(deadline, |pending| pending.min(deadline)));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn set(ips: &[&str]) -> Option<BTreeSet<IpAddr>> {
        Some(ips.iter().map(|ip| ip.parse().unwrap()).collect())
    }

    #[test]
    fn a_new_address_and_a_sleep_are_changes_and_nothing_else_is() {
        let (wall, monotonic) = (SystemTime::now(), Instant::now());
        let at = |wall_s: u64, monotonic_s: u64| (wall + Duration::from_secs(wall_s), monotonic + Duration::from_secs(monotonic_s));
        let mut detector = Detector { addresses: set(&["127.0.0.1", "192.168.1.191"]).unwrap(), wall, monotonic };
        let mut observe = |addresses, (wall, monotonic)| detector.observe(addresses, wall, monotonic);

        assert!(!observe(set(&["127.0.0.1", "192.168.1.191"]), at(1, 1)));
        assert!(!observe(None, at(2, 2)), "an unreadable list is not a change");
        assert!(observe(set(&["127.0.0.1", "172.20.10.4"]), at(3, 3)), "another Wi-Fi");
        assert!(!observe(set(&["127.0.0.1", "172.20.10.4"]), at(6, 4)), "a small clock correction");
        assert!(observe(set(&["127.0.0.1", "172.20.10.4"]), at(400, 5)), "back from sleep on the same network");
        assert!(!observe(set(&["127.0.0.1", "172.20.10.4"]), at(300, 6)), "the wall clock set back");
    }

    #[test]
    fn the_address_of_a_live_connection_is_not_lost() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let (_tx, addresses) = watch::channel(local_addresses().unwrap());
        let watch = NetWatch { addresses };
        assert!(!watch.lost(listener.local_addr().unwrap().ip()));
        assert!(watch.lost("192.0.2.1".parse().unwrap()));
        assert!(!watch.lost("fe80::1".parse().unwrap()), "link-local addresses are not watched");
    }

    #[test]
    fn a_network_change_shortens_the_wait_and_repeated_ones_do_not_extend_it() {
        let start = Instant::now();
        let at = |seconds| start + Duration::from_secs(seconds);
        let mut liveness = Liveness::new(Duration::from_secs(75), Duration::from_secs(10), start);

        assert_eq!(liveness.check(at(74)), Check::Wait);
        assert_eq!(liveness.check(at(75)), Check::Ping);
        assert_eq!(liveness.check(at(84)), Check::Wait);
        assert_eq!(liveness.check(at(85)), Check::Dead);

        liveness.inbound(at(100));
        liveness.network_changed(at(101));
        liveness.network_changed(at(104));
        assert_eq!(liveness.check(at(105)), Check::Wait);
        assert_eq!(liveness.check(at(106)), Check::Dead);

        liveness.network_changed(at(110));
        liveness.inbound(at(111));
        assert_eq!(liveness.check(at(120)), Check::Wait, "it answered: the connection survived the change");
    }
}
