import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { resolveBackendGatewayOverrides } from '../src/gateway-env.mjs';

test('claude fails closed without OPL Gateway key and injects ANTHROPIC_BASE_URL without trailing /v1 when configured', () => {
  const tmpDir = `/tmp/opl-gw-test-${process.pid}`;
  fs.mkdirSync(tmpDir, { recursive: true });
  const cfgPath = path.join(tmpDir, 'gateway.json');

  const savedEnv = {
    OPL_GATEWAY_CONFIG_PATH: process.env.OPL_GATEWAY_CONFIG_PATH,
    OPL_GATEWAY_CLAUDE_API_KEY: process.env.OPL_GATEWAY_CLAUDE_API_KEY,
    OPL_GATEWAY_CLAUDE_BASE_URL: process.env.OPL_GATEWAY_CLAUDE_BASE_URL,
    OPL_GATEWAY_GEMINI_API_KEY: process.env.OPL_GATEWAY_GEMINI_API_KEY,
    ANTHROPIC_API_KEY: process.env.ANTHROPIC_API_KEY,
    ANTHROPIC_BASE_URL: process.env.ANTHROPIC_BASE_URL,
  };

  try {
    process.env.OPL_GATEWAY_CONFIG_PATH = cfgPath;
    delete process.env.OPL_GATEWAY_CLAUDE_API_KEY;
    delete process.env.OPL_GATEWAY_CLAUDE_BASE_URL;
    delete process.env.OPL_GATEWAY_GEMINI_API_KEY;
    delete process.env.ANTHROPIC_API_KEY;
    delete process.env.ANTHROPIC_BASE_URL;

    // 1. Fail-closed when no OPL Gateway Claude key exists
    assert.throws(
      () => resolveBackendGatewayOverrides('claude'),
      /requires an OPL Gateway API key/i,
    );

    // 2. Injects OPL Gateway key + base URL (without /v1) + nonessential traffic disabled
    fs.writeFileSync(
      cfgPath,
      JSON.stringify({
        base_url: 'https://gateway.medopl.com/v1',
        claude_api_key: 'sk-opl-claude-test',
        gemini_api_key: 'sk-opl-gemini-test',
      }),
      { mode: 0o600 },
    );

    const claudeOv = resolveBackendGatewayOverrides('claude');
    assert.equal(claudeOv.env.ANTHROPIC_API_KEY, 'sk-opl-claude-test');
    assert.equal(claudeOv.env.ANTHROPIC_BASE_URL, 'https://gateway.medopl.com');
    assert.equal(claudeOv.env.CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC, '1');

    // 3. Antigravity injects --settings modelProvider=gemini + Gateway Gemini key
    const agyOv = resolveBackendGatewayOverrides('agy');
    assert.equal(agyOv.env.GEMINI_API_KEY, 'sk-opl-gemini-test');
    assert.equal(agyOv.env.GOOGLE_GEMINI_BASE_URL, 'https://gateway.medopl.com');
    assert.deepEqual(agyOv.extraArgs, ['--settings', '{"modelProvider":"gemini"}']);

    // 4. Codex & DSH inherit native opl-dsh / ~/.codex / ~/.dsh configs when not overridden
    assert.deepEqual(resolveBackendGatewayOverrides('codex'), { env: {}, extraArgs: [] });
    assert.deepEqual(resolveBackendGatewayOverrides('dsh'), { env: {}, extraArgs: [] });
  } finally {
    for (const [k, v] of Object.entries(savedEnv)) {
      if (v === undefined) delete process.env[k];
      else process.env[k] = v;
    }
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});
