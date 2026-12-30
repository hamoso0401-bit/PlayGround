#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_DIR"
PORT="${PORT:-3000}"
RUNNER_TEMP="${RUNNER_TEMP:-/home/runner/work/_temp}"
OUTPUT_DIR="$PROJECT_DIR/dist"

run() {
  /usr/bin/time -p "$@"
}

[[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT > 0 && PORT < 65536 )) || { echo "PORT must be between 1 and 65535." >&2; exit 1; }

if [[ -f "$PROJECT_DIR/package.json" ]]; then
  if [[ ! -d "$PROJECT_DIR/node_modules" ]]; then
    if [[ -f "$PROJECT_DIR/package-lock.json" ]]; then
      run npm ci --no-audit --no-fund
    else
      run npm install --no-audit --no-fund
    fi
  fi
  if node -e "const p=require('./package.json');process.exit(p.dependencies?.vite||p.devDependencies?.vite?0:1)"; then
    run npm run build -- --base=./
    OUTPUT_DIR="$PROJECT_DIR/dist"
  else
    run npm run build
    STATIC_DIR="$(node -e "const p=require('./package.json');process.stdout.write(p.omgithub?.staticDir||'dist')")"
    OUTPUT_DIR="$PROJECT_DIR/$STATIC_DIR"
  fi
elif [[ -f "$PROJECT_DIR/index.html" ]]; then
  run mkdir -p "$OUTPUT_DIR"
  run cp "$PROJECT_DIR/index.html" "$OUTPUT_DIR/index.html"
elif [[ -f "$OUTPUT_DIR/index.html" ]]; then
  :
else
  echo "No application entrypoint found. Add index.html, a Vite package.json, or a built dist/index.html inside $PROJECT_DIR." >&2
  exit 1
fi

[[ -f "$OUTPUT_DIR/index.html" ]] || { echo "Build did not create $OUTPUT_DIR/index.html." >&2; exit 1; }
OUTPUT_DIR="$(cd -- "$OUTPUT_DIR" && pwd)"
METADATA_DIR="$RUNNER_TEMP/omgithub-web"
run mkdir -p "$METADATA_DIR"
run node --input-type=module - "$PROJECT_DIR" "$OUTPUT_DIR" "$METADATA_DIR/deployment-output.json" <<'NODE'
import { writeFileSync } from 'node:fs'
const [project, directory, output] = process.argv.slice(2)
writeFileSync(output, `${JSON.stringify({ project, directory })}\n`)
NODE

export PROJECT_DIR OUTPUT_DIR PORT
exec node --input-type=module <<'NODE'
import { createReadStream, statSync } from 'node:fs'
import { createServer } from 'node:http'
import { extname, join, resolve } from 'node:path'
import { pipeline } from 'node:stream/promises'

const root = resolve(process.env.OUTPUT_DIR)
const mime = {
  '.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8', '.svg': 'image/svg+xml',
  '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.webp': 'image/webp',
  '.ico': 'image/x-icon', '.woff2': 'font/woff2'
}
const server = createServer(async (req, res) => {
  try {
    const pathname = decodeURIComponent(new URL(req.url, 'http://localhost').pathname)
    let file = resolve(root, `.${pathname}`)
    if (file !== root && !file.startsWith(`${root}/`)) {
      res.writeHead(403).end('Forbidden')
      return
    }
    try {
      if (statSync(file).isDirectory()) file = join(file, 'index.html')
      statSync(file)
    } catch {
      file = join(root, 'index.html')
    }
    res.setHeader('Content-Type', mime[extname(file)] || 'application/octet-stream')
    res.setHeader('Cache-Control', 'no-cache')
    await pipeline(createReadStream(file), res)
  } catch (error) {
    if (!res.headersSent) res.writeHead(404)
    res.end('Not found')
  }
})
server.listen(Number(process.env.PORT), '0.0.0.0', () => {
  console.log(`Serving ${root} on http://0.0.0.0:${process.env.PORT}`)
})
NODE
