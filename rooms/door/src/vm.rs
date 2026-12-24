//! Inside a virtual machine. Its engine on the Mac connects over vsock, which
//! no network and no other machine can reach; only the host (CID 2) is heard.
//!
//! One connection is one program. First comes one frame `p`: the working
//! folder, the number of arguments, the arguments, then the environment, each
//! ended by a zero byte. Then frames both ways: a kind, a length (u32, little
//! endian) and that many bytes. To the program: `i` input, `c` input ends.
//! From it: `o` output, `x` its exit code as text, `e` why it did not start.
//! When the connection ends before the program, it and all it started end too;
//! what it leaves in the background when it ends by itself goes on.
use crate::{doors, small, Both};
use std::ffi::{c_int, c_void, OsStr};
use std::fs::File;
use std::io::{Error, ErrorKind, Read, Result, Write};
use std::net::Shutdown;
use std::os::fd::{AsRawFd, FromRawFd};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::process::{CommandExt, ExitStatusExt};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

const AF_VSOCK: c_int = 40;
const HOST: u32 = 2;
const ANY: u32 = u32::MAX;
const WORK: u32 = 4000;
const DOOR: u32 = 3128;
const MOST: usize = 1 << 20;

#[repr(C)]
struct Address {
    family: u16,
    reserved: u16,
    port: u32,
    cid: u32,
    zero: [u8; 4],
}

extern "C" {
    fn socket(domain: c_int, kind: c_int, protocol: c_int) -> c_int;
    fn bind(fd: c_int, a: *const c_void, n: u32) -> c_int;
    fn listen(fd: c_int, n: c_int) -> c_int;
    fn accept4(fd: c_int, a: *mut c_void, n: *mut u32, flags: c_int) -> c_int;
    fn connect(fd: c_int, a: *const c_void, n: u32) -> c_int;
    fn shutdown(fd: c_int, how: c_int) -> c_int;
    fn kill(pid: c_int, signal: c_int) -> c_int;
}

const STREAM_CLOEXEC: c_int = 1 | 0o2000000;

pub struct Line(File);

impl Read for Line {
    fn read(&mut self, b: &mut [u8]) -> Result<usize> {
        self.0.read(b)
    }
}
impl Write for Line {
    fn write(&mut self, b: &[u8]) -> Result<usize> {
        self.0.write(b)
    }
    fn flush(&mut self) -> Result<()> {
        Ok(())
    }
}
impl Both for Line {
    fn twin(&self) -> Result<Self> {
        Ok(Line(self.0.try_clone()?))
    }
    fn end(&self, how: Shutdown) {
        let how = match how {
            Shutdown::Read => 0,
            Shutdown::Write => 1,
            Shutdown::Both => 2,
        };
        unsafe { shutdown(self.0.as_raw_fd(), how) };
    }
}

fn check(n: c_int) -> Result<c_int> {
    if n < 0 {
        Err(Error::last_os_error())
    } else {
        Ok(n)
    }
}

fn place(cid: u32, port: u32) -> Address {
    Address {
        family: AF_VSOCK as u16,
        reserved: 0,
        port,
        cid,
        zero: [0; 4],
    }
}

fn open() -> Result<Line> {
    // SAFETY: a new descriptor that nobody else owns.
    Ok(Line(unsafe {
        File::from_raw_fd(check(socket(AF_VSOCK, STREAM_CLOEXEC, 0))?)
    }))
}

fn to_door() -> Result<Line> {
    let (l, a) = (open()?, place(HOST, DOOR));
    check(unsafe {
        connect(
            l.0.as_raw_fd(),
            (&raw const a).cast(),
            size_of::<Address>() as u32,
        )
    })?;
    Ok(l)
}

fn frame(l: &mut impl Read) -> Result<(u8, Vec<u8>)> {
    let mut head = [0; 5];
    l.read_exact(&mut head)?;
    let n = u32::from_le_bytes([head[1], head[2], head[3], head[4]]) as usize;
    if n > MOST {
        return Err(ErrorKind::InvalidData.into());
    }
    let mut body = vec![0; n];
    l.read_exact(&mut body)?;
    Ok((head[0], body))
}

fn say(l: &Mutex<Line>, kind: u8, body: &[u8]) -> Result<()> {
    let mut all = Vec::with_capacity(body.len() + 5);
    all.push(kind);
    all.extend((body.len() as u32).to_le_bytes());
    all.extend(body);
    l.lock()
        .map_err(|_| Error::from(ErrorKind::Other))?
        .write_all(&all)
}

pub fn command(body: &[u8]) -> Option<Command> {
    let mut parts = body
        .strip_suffix(&[0])?
        .split(|b| *b == 0)
        .map(OsStr::from_bytes);
    let cwd = parts.next()?;
    let n: usize = parts.next()?.to_str()?.parse().ok()?;
    let args: Vec<_> = parts.by_ref().take(n).collect();
    if n == 0 || args.len() != n {
        return None;
    }
    let mut c = Command::new(args[0]);
    c.args(&args[1..]).current_dir(cwd).env_clear();
    for pair in parts {
        let bytes = pair.as_bytes();
        let at = bytes.iter().position(|b| *b == b'=')?;
        c.env(
            OsStr::from_bytes(&bytes[..at]),
            OsStr::from_bytes(&bytes[at + 1..]),
        );
    }
    Some(c)
}

fn work(mut line: Line) -> Result<()> {
    let out = Arc::new(Mutex::new(line.twin()?));
    let (kind, body) = frame(&mut line)?;
    let Some(mut c) = command(&body).filter(|_| kind == b'p') else {
        return say(&out, b'e', b"that is no program");
    };
    // Both outputs are one pipe, so they arrive in the order they were written.
    let (mut printed, pen) = std::io::pipe()?;
    c.stdin(Stdio::piped())
        .stdout(pen.try_clone()?)
        .stderr(pen)
        .process_group(0);
    let mut child = match c.spawn() {
        Ok(child) => child,
        Err(e) => return say(&out, b'e', e.to_string().as_bytes()),
    };
    drop(c); // its ends of the pipe
    let group = child.id() as c_int;
    let ended = Arc::new(AtomicBool::new(false));
    let over = ended.clone();
    let mut input = child.stdin.take();
    small(move || loop {
        match frame(&mut line) {
            Ok((b'i', data)) => {
                if input.as_mut().is_some_and(|i| i.write_all(&data).is_err()) {
                    input = None; // it does not read on
                }
            }
            Ok((b'c', _)) => input = None,
            Ok(_) => {}
            Err(_) => {
                if !over.load(Ordering::SeqCst) {
                    unsafe { kill(-group, 9) };
                }
                return;
            }
        }
    });
    let printer = out.clone();
    let done = std::thread::spawn(move || {
        let mut b = [0; 32 * 1024];
        while let Ok(n) = printed.read(&mut b) {
            if n == 0 || say(&printer, b'o', &b[..n]).is_err() {
                break;
            }
        }
    });
    let status = child.wait()?;
    ended.store(true, Ordering::SeqCst);
    // What it left in the background may hold the pipe: a short time for the rest, not for ever.
    for _ in 0..20 {
        if done.is_finished() {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    let code = status
        .code()
        .unwrap_or_else(|| 128 + status.signal().unwrap_or(0));
    say(&out, b'x', code.to_string().as_bytes())
}

pub fn main() -> Result<()> {
    small(|| {
        let _ = doors(to_door);
    });
    let (l, a) = (open()?, place(ANY, WORK));
    let size = size_of::<Address>() as u32;
    check(unsafe { bind(l.0.as_raw_fd(), (&raw const a).cast(), size) })?;
    check(unsafe { listen(l.0.as_raw_fd(), 64) })?;
    loop {
        let (mut from, mut n) = (place(0, 0), size);
        let fd = unsafe { accept4(l.0.as_raw_fd(), (&raw mut from).cast(), &mut n, 0o2000000) };
        if fd < 0 {
            std::thread::sleep(std::time::Duration::from_millis(50));
            continue;
        }
        // SAFETY: accept gave us this descriptor.
        let line = Line(unsafe { File::from_raw_fd(fd) });
        if from.cid == HOST {
            small(move || {
                let _ = work(line);
            });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::command;

    #[test]
    fn a_program_is_read_and_nonsense_is_not() {
        let c = command(b"/work\x002\0echo\0a b\0A=1=2\0").unwrap();
        assert_eq!(c.get_program(), "echo");
        assert_eq!(c.get_args().collect::<Vec<_>>(), ["a b"]);
        assert_eq!(c.get_envs().next().unwrap().1.unwrap(), "1=2");
        for bad in [&b""[..], b"/\0", b"/\x000\0", b"/\x003\0a\0", b"/\x001\0a"] {
            assert!(command(bad).is_none());
        }
    }
}
