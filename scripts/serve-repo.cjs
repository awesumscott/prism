#!/usr/bin/env node
// Serves src/, examples/ and zig-out/ of this repository over HTTP: the one server the web check
// (web-check.cjs, which require()s `serve`) and the Windows UIA/NVDA checks (bindings/csharp/win-*-check.sh,
// which run it as `node scripts/serve-repo.cjs <host> <port>`) share. Port 0 picks a free one. Prints
// "listening <port>" once bound; the CLI form also logs each request line to stderr.
'use strict';
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '..');
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.wasm': 'application/wasm' };

function serve(host, port, log) {
	const server = http.createServer((req, res) => {
		if (log) console.error(req.method, req.url);
		const p = decodeURIComponent(new URL(req.url, 'http://x').pathname);
		const file = path.join(ROOT, p);
		if (!/^\/(src|examples|zig-out)\//.test(p) || p.includes('..') || !fs.existsSync(file) || !fs.statSync(file).isFile()) {
			res.writeHead(404).end();
			return;
		}
		res.writeHead(200, { 'content-type': TYPES[path.extname(file)] || 'application/octet-stream', 'cache-control': 'no-store' });
		res.end(fs.readFileSync(file));
	});
	return new Promise((resolve) => server.listen(port, host, () => resolve(server)));
}

module.exports = { serve };

if (require.main === module) {
	const [host, port] = process.argv.slice(2);
	if (!host || port === undefined) {
		console.error('usage: serve-repo.cjs <host> <port>');
		process.exit(2);
	}
	serve(host, Number(port), true).then((s) => console.log('listening ' + s.address().port));
}
