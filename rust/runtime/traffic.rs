//! Read the kernel counters of the SSH transport, excluding forwarded client sockets.
use std::io::{self, Read};
use std::os::fd::OwnedFd;
use std::os::unix::net::UnixStream;
use std::process::{Child, Command, Stdio};
use std::task::Poll;
use std::time::{Duration, Instant};

#[derive(Clone, PartialEq, Eq)]
pub(crate) struct Flow {
    pid: i32,
    socket: String,
}

#[derive(Clone, Copy, Default)]
pub(crate) struct Traffic {
    pub rtt_ms: Option<f64>,
    pub received: u64,
    pub sent: u64,
    pub rates: Option<(f64, f64)>,
}

// At authentication the master has ClearAllForwardings=yes. Pin the unique
// established TCP socket in its process group before installing any forwards.
// ProxyJump's transport belongs to a child. Shared or ambiguous transports
// cannot be attributed to this session.
pub(super) fn discover(master: u32, pending: &mut Option<Snapshot>) -> Poll<Option<Flow>> {
    if pending.is_none() {
        let mut group = [0i32; 64];
        let count = unsafe {
            libc::proc_listpgrppids(
                master as i32,
                group.as_mut_ptr().cast(),
                size_of_val(&group) as i32,
            )
        };
        if count <= 0 || count as usize >= group.len() {
            return Poll::Ready(None);
        }
        let pids = &group[..count as usize];
        if !pids.contains(&(master as i32)) {
            return Poll::Ready(None);
        }
        *pending = Snapshot::start(pids).ok();
    }
    let Some(job) = pending else {
        return Poll::Ready(None);
    };
    let output = match job.poll() {
        Poll::Pending => return Poll::Pending,
        Poll::Ready(output) => output,
    };
    *pending = None;
    Poll::Ready(output.and_then(|output| {
        let mut flows = rows(&output).into_iter();
        let (flow, _) = flows.next()?;
        flows.next().is_none().then_some(flow)
    }))
}

pub(super) struct Snapshot {
    child: Child,
    output: UnixStream,
    bytes: Vec<u8>,
    started: Instant,
}

impl Snapshot {
    fn start(pids: &[i32]) -> io::Result<Self> {
        let (output, writer) = UnixStream::pair()?;
        output.set_nonblocking(true)?;
        let mut command = Command::new("/usr/bin/nettop");
        command.args([
            "-n",
            "-x",
            "-m",
            "tcp",
            "-L",
            "1",
            "-J",
            "state,bytes_in,bytes_out,rtt_avg",
        ]);
        for pid in pids {
            command.arg("-p").arg(pid.to_string());
        }
        let child = command
            .env("LC_ALL", "C")
            .stdin(Stdio::null())
            .stdout(Stdio::from(OwnedFd::from(writer)))
            .stderr(Stdio::null())
            .spawn()?;
        Ok(Self {
            child,
            output,
            bytes: Vec::new(),
            started: Instant::now(),
        })
    }

    fn poll(&mut self) -> Poll<Option<String>> {
        // Bound the cost of querying a busy SSH process, including on quit.
        const LIMIT: usize = 512 * 1024;
        let count = self.bytes.len();
        let read = (&self.output)
            .take((LIMIT - count) as u64)
            .read_to_end(&mut self.bytes);
        if self.bytes.len() >= LIMIT {
            return Poll::Ready(None);
        }
        match read {
            Ok(_) => match self.child.try_wait() {
                Ok(Some(status)) if status.success() => {
                    return Poll::Ready(String::from_utf8(std::mem::take(&mut self.bytes)).ok());
                }
                Ok(None) => {}
                _ => return Poll::Ready(None),
            },
            Err(e) if e.kind() == io::ErrorKind::WouldBlock => {}
            Err(_) => return Poll::Ready(None),
        }
        if self.started.elapsed() >= Duration::from_secs(2) {
            Poll::Ready(None)
        } else {
            Poll::Pending
        }
    }
}

impl Drop for Snapshot {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn rows(output: &str) -> Vec<(Flow, Traffic)> {
    let mut lines = output.lines();
    let header: Vec<_> = lines.next().unwrap_or_default().split(',').collect();
    let column = |key: &str| header.iter().position(|&name| name == key);
    let (Some(state), Some(rx), Some(tx), Some(rtt)) = (
        column("state"),
        column("bytes_in"),
        column("bytes_out"),
        column("rtt_avg"),
    ) else {
        return Vec::new();
    };
    let mut pid = None;
    let mut result = Vec::new();
    for line in lines {
        let fields: Vec<_> = line.split(',').collect();
        let name = fields[0].trim();
        if !name.starts_with("tcp4 ") && !name.starts_with("tcp6 ") {
            pid = name
                .rsplit_once('.')
                .and_then(|(_, value)| value.parse::<i32>().ok());
            continue;
        }
        let field = |i| fields.get(i).copied().unwrap_or("").trim();
        if field(state) == "Established"
            && let (Some(pid), Ok(received), Ok(sent)) = (pid, field(rx).parse(), field(tx).parse())
        {
            let rtt_ms = field(rtt)
                .strip_suffix("ms")
                .and_then(|s| s.trim().parse::<f64>().ok())
                .filter(|v| v.is_finite() && *v >= 0.);
            result.push((
                Flow {
                    pid,
                    socket: name.into(),
                },
                Traffic {
                    received,
                    sent,
                    rtt_ms,
                    rates: None,
                },
            ));
        }
    }
    result
}

#[derive(Default)]
pub(crate) struct Sampler {
    flow: Option<Flow>,
    pending: Option<Snapshot>,
    last: Option<(Instant, Traffic)>,
    next: Option<Instant>,
    pub unavailable: bool,
}

impl Sampler {
    pub fn read(&mut self, flow: Option<&Flow>) -> Option<Traffic> {
        if self.flow.as_ref() != flow {
            *self = Self {
                flow: flow.cloned(),
                ..Self::default()
            };
        }
        let flow = flow?;
        let now = Instant::now();
        if let Some(job) = &mut self.pending {
            if let Poll::Ready(output) = job.poll() {
                let current = output.and_then(|text| {
                    rows(&text)
                        .into_iter()
                        .find_map(|(key, sample)| (key == *flow).then_some(sample))
                });
                let timestamp = job.started;
                self.last = current.map(|mut sample| {
                    if let Some((prior, previous)) = self.last {
                        sample.rates = rates(previous, sample, timestamp.duration_since(prior));
                    }
                    (timestamp, sample)
                });
                self.unavailable = self.last.is_none();
                self.pending = None;
                self.next = Some(now + Duration::from_secs(1));
            }
        } else if self.next.is_none_or(|next| now >= next) {
            self.pending = Snapshot::start(&[flow.pid]).ok();
            if self.pending.is_none() {
                self.last = None;
                self.unavailable = true;
                self.next = Some(now + Duration::from_secs(2));
            }
        }
        self.last.map(|(_, sample)| sample)
    }
}

fn rates(previous: Traffic, current: Traffic, interval: Duration) -> Option<(f64, f64)> {
    if interval.is_zero() || interval > Duration::from_secs(5) {
        return None;
    }
    Some((
        current.received.checked_sub(previous.received)? as f64 / interval.as_secs_f64(),
        current.sent.checked_sub(previous.sent)? as f64 / interval.as_secs_f64(),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn selects_socket_rows_and_reads_named_columns() {
        let output = ",state,bytes_out,rtt_avg,bytes_in,\nssh.42,,700,,300,\ntcp4 127.0.0.1:9<->*:*,Listen,,,,\ntcp6 ::1.123<->::1.22,Established,400,1.75 ms,200,\nssh.43,,0,,0,\ntcp4 127.0.0.1:3<->127.0.0.1:22,Established,0,,0,";
        let data = rows(output);
        assert_eq!(data.len(), 2);
        assert_eq!(
            (
                data[0].0.pid,
                data[0].1.sent,
                data[0].1.received,
                data[0].1.rtt_ms
            ),
            (42, 400, 200, Some(1.75))
        );
        assert_eq!((data[1].0.pid, data[1].1.rtt_ms), (43, None));
        assert!(rows("bad header\nssh.1,123,456").is_empty());
    }

    #[test]
    fn rates_require_two_monotonic_fresh_samples() {
        let before = Traffic::default();
        let after = Traffic {
            received: 400,
            sent: 200,
            ..before
        };
        assert_eq!(
            rates(before, after, Duration::from_secs(2)),
            Some((200., 100.))
        );
        assert_eq!(rates(after, before, Duration::from_secs(1)), None);
        assert_eq!(rates(before, after, Duration::ZERO), None);
        assert_eq!(rates(before, after, Duration::from_secs(20)), None);
    }
}
