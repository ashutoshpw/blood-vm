"""A web service that works a little for each answer: SQLite, NumPy, hashing."""
import hashlib, json, sqlite3
from http.server import BaseHTTPRequestHandler, HTTPServer
import numpy

def work(seed):
    db = sqlite3.connect(":memory:")
    db.execute("create table t (k integer, v text)")
    db.executemany("insert into t values (?, ?)", ((i * seed % 997, f"row {i}") for i in range(2000)))
    rows = db.execute("select k, count(*), max(v) from t group by k order by k").fetchall()
    a = (numpy.arange(120 * 120, dtype=numpy.int64) * seed % 101).reshape(120, 120)
    return hashlib.sha256((json.dumps(rows) + str(int((a @ a).sum()))).encode()).hexdigest()

class Service(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    # One packet for head and body, or the client's delayed ACK adds 40 ms.
    wbufsize = -1
    disable_nagle_algorithm = True
    def do_GET(self):
        body = work(int(self.path[1:])).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *_): pass

if __name__ == "__main__":
    work(1)
    HTTPServer(("", 8001), Service).serve_forever()
