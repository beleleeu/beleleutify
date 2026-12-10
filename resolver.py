# Resolvedor persistente do beleleutify: mantem o yt-dlp ja importado e responde pedidos locais.
# Uso: python resolver.py <yt-dlp.pyz> <arquivo-porta>
import sys, os, socket, threading, secrets

sys.path.insert(0, sys.argv[1])
portfile = sys.argv[2]
import yt_dlp

tl = threading.local()


class Cap:
    encoding = "utf-8"
    errors = "replace"

    def __init__(self, keep):
        self.keep = keep
        self.buffer = self

    def write(self, x):
        b = getattr(tl, "buf", None)
        if b is not None and self.keep:
            b.append(x if isinstance(x, bytes) else x.encode("utf-8", "replace"))
        return len(x)

    def flush(self):
        pass

    def isatty(self):
        return False

    def fileno(self):
        raise OSError("sem fileno")


sys.stdout = Cap(True)
sys.stderr = Cap(False)

DENY = ("--exec", "--netrc-cmd", "--external-downloader", "--use-postprocessor", "--plugin", "--config", "--batch", "-a")
token = secrets.token_hex(8)


def handle(conn):
    try:
        data = b""
        while True:
            chunk = conn.recv(65536)
            if not chunk:
                break
            data += chunk
        lines = data.decode("utf-8", "replace").split("\n")
        if lines[0] != token:
            return
        args = [a for a in lines[1:] if a != ""]
        if any(a.startswith(DENY) for a in args):
            conn.sendall(b"\x01")
            return
        tl.buf = []
        code = 0
        try:
            yt_dlp.main(args)
        except SystemExit as e:
            code = e.code if isinstance(e.code, int) else (0 if e.code is None else 1)
        except BaseException:
            code = 1
        conn.sendall(bytes([code & 255]) + b"".join(tl.buf))
    except Exception:
        pass
    finally:
        try:
            conn.close()
        except Exception:
            pass


def warm():
    tl.buf = []
    try:
        yt_dlp.main(["--ignore-config", "--no-warnings", "--simulate", "--no-playlist", "-f", "bestaudio/best",
                     "--extractor-args", "youtube:player_client=android_vr",
                     "https://www.youtube.com/watch?v=syqJAgTQdlU"])
    except BaseException:
        pass


srv = socket.socket()
srv.bind(("127.0.0.1", 0))
srv.listen(16)
with open(portfile + ".tmp", "w") as f:
    f.write("%d %s" % (srv.getsockname()[1], token))
os.replace(portfile + ".tmp", portfile)
threading.Thread(target=warm, daemon=True).start()
while True:
    c, _ = srv.accept()
    threading.Thread(target=handle, args=(c,), daemon=True).start()
