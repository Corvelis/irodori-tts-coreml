"""Run the opt-in Swift download tests against local PDD2 and Small MF distributions."""
import argparse
import http.server
import json
import os
from pathlib import Path
import shutil
import subprocess
import threading
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('pdd2', type=Path, help='Directory containing PDD2 distribution.json')
    parser.add_argument('int8', type=Path, help='Directory containing MF INT8 distribution.json')
    parser.add_argument('--all', action='store_true', help='Run the entire package test suite')
    parser.add_argument('--scratch-path', type=Path)
    args = parser.parse_args()
    routes = {}
    for name, directory in [('int8', args.int8), ('pdd2', args.pdd2)]:
        directory = directory.resolve(strict=True)
        index = directory / 'distribution.json'
        for key in ['distribution.json'] + [f['path'] for f in json.loads(index.read_bytes())['files']]:
            path = (directory / key).resolve(strict=True)
            path.relative_to(directory)
            if not path.is_file():
                raise ValueError('Missing distribution file')
            routes['/' + name + '/' + key] = path

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            route = unquote(self.path)
            fault = route.split('/')[1]
            if fault in ('bad-index', 'bad-file'):
                route = route[len(fault) + 1:]
            path = routes.get(route)
            if not path:
                return self.send_error(404)
            bad = (fault == 'bad-index' and path == routes['/pdd2/distribution.json']) or (
                fault == 'bad-file' and path.name != 'distribution.json')
            self.send_response(200)
            self.send_header('Content-Length', str(path.stat().st_size))
            self.end_headers()
            with path.open('rb') as stream:
                if bad:
                    self.wfile.write(bytes([stream.read(1)[0] ^ 1]))
                shutil.copyfileobj(stream, self.wfile)

    with http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            env = dict(os.environ, IRODORI_TEST_MIRROR='http://127.0.0.1:%d' % server.server_port)
            cmd = ['swift', 'test', '-c', 'release', '--package-path', str(ROOT)]
            if not args.all:
                cmd += ['--filter', 'StandaloneDownloadTests']
            if args.scratch_path:
                cmd += ['--scratch-path', str(args.scratch_path)]
            raise SystemExit(subprocess.call(cmd, env=env))
        finally:
            server.shutdown()
            thread.join()


if __name__ == '__main__':
    main()
