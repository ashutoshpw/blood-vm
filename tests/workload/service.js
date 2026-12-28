// A web service that works a little for each answer: objects, sorting, hashing.
const { createHash } = require("crypto");
function work(seed) {
  const rows = Array.from({ length: 5000 }, (_, i) => ({ key: (i * seed) % 997, name: `row ${i}` }));
  rows.sort((a, b) => a.key - b.key || (a.name < b.name ? -1 : 1));
  return createHash("sha256").update(JSON.stringify(rows)).digest("hex");
}
if (process.argv[2]) console.log(work(Number(process.argv[2])));
else {
  work(1);
  require("http").createServer((q, a) => { const b = work(Number(q.url.slice(1))); a.writeHead(200, { "Content-Length": b.length }); a.end(b); }).listen(8002, "0.0.0.0");
}
