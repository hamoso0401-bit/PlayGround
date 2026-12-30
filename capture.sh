#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_DIR"
: "${RUNTIME_DIR:?RUNTIME_DIR must point to the worker runtime}"
: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL}"
: "${CAPTURE_DIR:?Set CAPTURE_DIR to the evidence directory}"

/usr/bin/time -p mkdir -p "$CAPTURE_DIR"
/usr/bin/time -p node --input-type=module - "$CAPTURE_URL" "$CAPTURE_DIR" <<'NODE'
import { createRequire } from 'node:module'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

const [url, output] = process.argv.slice(2)
const runtime = join(process.env.HOME, '.local/share/omgithub-playwright')
const require = createRequire(join(runtime, 'package.json'))
const { chromium } = require('playwright')
const configFile = process.platform === 'darwin' ? 'metal.json' : 'linux.json'
const config = JSON.parse(readFileSync(join(runtime, configFile), 'utf8'))
if (process.platform === 'linux') process.env.DISPLAY ||= `:${readFileSync(join(runtime, 'display'), 'utf8').trim()}`

let browser
let exitCode = 0
let infrastructureFailure = false
const defects = []
const transient = error => {
  infrastructureFailure = true
  console.error(`Temporary browser/navigation failure: ${error.message}`)
}

try {
  try {
    browser = await chromium.launch({ ...config.browser.launchOptions, timeout: 30000 })
  } catch (error) {
    transient(error)
  }
  if (browser) {
    for (const [name, width, height] of [['desktop', 1280, 800], ['mobile', 390, 844]]) {
      let page
      try {
        page = await browser.newPage({ viewport: { width, height } })
        page.setDefaultTimeout(30000)
        page.on('pageerror', error => defects.push(`${name} page error: ${error.message}`))
        page.on('response', response => {
          if (response.status() >= 500) transient(new Error(`HTTP ${response.status()} for ${response.url()}`))
          else if (response.status() >= 400 && new URL(response.url()).origin === new URL(url).origin) {
            defects.push(`${name} HTTP ${response.status()}: ${response.url()}`)
          }
        })
        let response
        try {
          response = await page.goto(url, { waitUntil: 'load', timeout: 45000 })
        } catch (error) {
          transient(error)
          break
        }
        if (!response) {
          transient(new Error(`No document response for ${url}`))
          break
        }
        await page.locator(process.env.CAPTURE_READY_SELECTOR || 'body').waitFor({ state: 'visible' })
        await page.evaluate(() => document.fonts ? document.fonts.ready.then(() => true) : true)
        await page.screenshot({ path: join(output, `final-${name}.png`), timeout: 30000 })
        console.log(`Saved ${name} capture (${width}x${height}) to ${join(output, `final-${name}.png`)}`)
      } catch (error) {
        defects.push(`${name} render/capture failure: ${error.message}`)
        console.error(error)
      } finally {
        await page?.close().catch(error => transient(error))
      }
    }
  }
} finally {
  await browser?.close().catch(error => transient(error))
}

if (defects.length) {
  console.error(`Capture found rendering defects: ${defects.join('; ')}`)
  exitCode = 1
} else if (infrastructureFailure) {
  exitCode = 75
}
process.exitCode = exitCode
NODE
