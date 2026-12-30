#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_DIR"
PORT="${PORT:-3000}"
export PORT

run() { /usr/bin/time -p "$@"; }
run test -f package.json
run npm ci --no-audit --no-fund

build_needed="$(run node -e '
const fs = require("node:fs");
const out = "dist/index.html";
const inputs = ["index.html", "package.json", "package-lock.json", "src/main.js"];
const built = fs.existsSync(out) ? fs.statSync(out).mtimeMs : -1;
console.log(!fs.existsSync(out) || inputs.some((file) => !fs.existsSync(file) || fs.statSync(file).mtimeMs > built) ? "true" : "false");
')"
if [[ "$build_needed" == true ]]; then
  run npm run build -- --bypass-lock
fi

run mkdir -p /home/runner/work/_temp/omgithub-web
run node -e '
const fs = require("node:fs");
const path = require("node:path");
const project = process.cwd();
const target = "/home/runner/work/_temp/omgithub-web/deployment-output.json";
const value = { project, directory: path.join(project, "dist") };
fs.writeFileSync(target + ".tmp", JSON.stringify(value));
fs.renameSync(target + ".tmp", target);
'

run npm run preview -- --host 0.0.0.0 --port "$PORT" --strictPort
