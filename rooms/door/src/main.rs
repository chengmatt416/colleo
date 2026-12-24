//! Runs inside a room. Programs there know proxies as an address and a port;
//! Colleo's door is a socket of another kind. This connects one to the other,
//! no more: who may go where is decided on the other side, outside the room.
//!
//! `colleo-door` in a sandbox: the door is a unix socket.
//! `colleo-door vm` in a virtual machine: the door is a vsock port of the
//! engine, and this program also does what the engine asks (vm.rs).
use std::io::{copy, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::os::unix::net::UnixStream;
use std::thread;

#[cfg(target_os = "linux")]
mod vm;

const DOOR: &str = "/run/colleo-door.sock";

pub fn small<F: FnOnce() + Send + 'static>(work: F) {
    // A failed thread is one failed connection, not the end of the program.
    let _ = thread::Builder::new().stack_size(128 * 1024).spawn(work);
}

pub trait Both: Read + Write + Send + Sized + 'static {
    fn twin(&self) -> std::io::Result<Self>;
    fn end(&self, how: Shutdown);
}

impl Both for UnixStream {
    fn twin(&self) -> std::io::Result<Self> {
        self.try_clone()
    }
    fn end(&self, how: Shutdown) {
        let _ = self.shutdown(how);
    }
}

fn serve<D: Both>(mut inside: TcpStream, door: std::io::Result<D>) -> std::io::Result<()> {
    let mut door = match door {
        Ok(d) => d,
        Err(_) => {
            return inside.write_all(
                b"HTTP/1.1 502 Closed\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            )
        }
    };
    let (mut from_inside, mut to_door) = (inside.try_clone()?, door.twin()?);
    small(move || {
        let _ = copy(&mut from_inside, &mut to_door);
        to_door.end(Shutdown::Write);
    });
    let _ = copy(&mut door, &mut inside);
    let _ = inside.shutdown(Shutdown::Both);
    Ok(())
}

pub fn doors<D: Both>(connect: fn() -> std::io::Result<D>) -> std::io::Result<()> {
    for inside in TcpListener::bind("127.0.0.1:3128")?.incoming().flatten() {
        small(move || {
            let _ = serve(inside, connect());
        });
    }
    Ok(())
}

fn main() -> std::io::Result<()> {
    #[cfg(target_os = "linux")]
    if std::env::args().nth(1).as_deref() == Some("vm") {
        return vm::main();
    }
    doors(|| UnixStream::connect(DOOR))
}
