'use strict';

// Upstream echo for the spike: replies 200 with every request header it received, sorted, one per line.
const http = require('node:http');

const PORT = 8080;

const server = http.createServer((req, res) => {
  const lines = [];
  for (let i = 0; i < req.rawHeaders.length; i += 2) {
    lines.push(req.rawHeaders[i] + ': ' + req.rawHeaders[i + 1]);
  }
  lines.sort((a, b) => {
    const la = a.toLowerCase();
    const lb = b.toLowerCase();
    if (la < lb) return -1;
    if (la > lb) return 1;
    return 0;
  });

  const body = lines.join('\n') + '\n';
  res.writeHead(200, {
    'Content-Type': 'text/plain; charset=utf-8',
    'Content-Length': Buffer.byteLength(body),
  });
  res.end(body);
});

server.listen(PORT, '0.0.0.0');
