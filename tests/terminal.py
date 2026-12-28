"""Checks who has the terminal: the guest while it runs, the user before and after.

Usage: terminal.py COMMAND..., which starts a guest that ends by itself.
"""
import fcntl, os, pty, signal, subprocess, sys, termios, time

fd, slave = pty.openpty()  # `slave` stays open, so the settings are readable at the end
def take_terminal(): os.setsid(); fcntl.ioctl(0, termios.TIOCSCTTY, 0)
OURS = termios.ICANON | termios.ECHO | termios.ISIG
flags = lambda: termios.tcgetattr(fd)[3] & OURS
before, during, seen, typed = flags(), [], b"", False
signal.alarm(60)
program = subprocess.Popen(sys.argv[1:], stdin=slave, stdout=slave, stderr=slave, preexec_fn=take_terminal)
os.set_blocking(fd, False)
while True:
    ended = program.poll() is not None
    try: part = os.read(fd, 65536)
    except OSError: part = b""  # nothing right now, or the last program is gone
    seen += part
    if not part:
        if ended: break
        time.sleep(0.001)
    if not typed and b"guest started" in seen:
        typed = True
        during.append(flags())
        os.write(fd, b"\x03")  # Ctrl-C is the guest's
after = flags()
good = before == OURS and during == [0] and after == OURS and b"exit_code=0" in seen
print("ok terminal" if good else f"not ok terminal: {before:x} {during} {after:x}\n{seen[-1500:].decode(errors='replace')}")
sys.exit(not good)
