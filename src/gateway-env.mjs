import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const DEFAULT_GATEWAY_BASE_URL = 'https://gateway.medopl.com/v1';

export function getGatewayConfigPath() {
  if (process.env.OPL_GATEWAY_CONFIG_PATH) {
    return process.env.OPL_GATEWAY_CONFIG_PATH;
  }
  const home = process.env.OPL_USER_HOME || os.homedir();
  const preferred = path.join(home, '.config', 'opl-gemini-companion', 'gateway.json');
  if (fs.existsSync(preferred)) return preferred;
  const legacy = path.join(home, '.config', 'opl-gemini-mac-bridge', 'gateway.json');
  if (fs.existsSync(legacy)) return legacy;
  return preferred;
}

function readGatewayConfigFile() {
  const filePath = getGatewayConfigPath();
  try {
    const raw = fs.readFileSync(filePath, 'utf8');
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === 'object' ? parsed : {};
  } catch {
    return {};
  }
}

function stripTrailingV1(url) {
  return String(url || '').trim().replace(/\/+$/, '').replace(/\/v1$/i, '');
}

function ensureTrailingV1(url) {
  const clean = String(url || '').trim().replace(/\/+$/, '');
  if (!clean) return DEFAULT_GATEWAY_BASE_URL;
  return /\/v1$/i.test(clean) ? clean : `${clean}/v1`;
}

export function resolveGatewayConfig() {
  const fileCfg = readGatewayConfigFile();
  const baseUrl =
    process.env.OPL_GATEWAY_BASE_URL ||
    fileCfg.base_url ||
    fileCfg.baseUrl ||
    DEFAULT_GATEWAY_BASE_URL;

  const claudeKey =
    process.env.OPL_GATEWAY_CLAUDE_API_KEY ||
    fileCfg.claude_api_key ||
    fileCfg.claudeApiKey ||
    (process.env.ANTHROPIC_BASE_URL && process.env.ANTHROPIC_API_KEY ? process.env.ANTHROPIC_API_KEY : null) ||
    null;

  const claudeBaseUrl = stripTrailingV1(
    process.env.OPL_GATEWAY_CLAUDE_BASE_URL ||
      fileCfg.claude_base_url ||
      fileCfg.claudeBaseUrl ||
      process.env.ANTHROPIC_BASE_URL ||
      baseUrl,
  );

  const geminiKey =
    process.env.OPL_GATEWAY_GEMINI_API_KEY ||
    fileCfg.gemini_api_key ||
    fileCfg.geminiApiKey ||
    null;

  const geminiBaseUrl = stripTrailingV1(
    process.env.OPL_GATEWAY_GEMINI_BASE_URL ||
      fileCfg.gemini_base_url ||
      fileCfg.geminiBaseUrl ||
      baseUrl,
  );

  const openaiKey =
    process.env.OPL_GATEWAY_OPENAI_API_KEY ||
    fileCfg.openai_api_key ||
    fileCfg.openaiApiKey ||
    null;

  const openaiBaseUrl = ensureTrailingV1(
    process.env.OPL_GATEWAY_OPENAI_BASE_URL ||
      fileCfg.openai_base_url ||
      fileCfg.openaiBaseUrl ||
      baseUrl,
  );

  return {
    configPath: getGatewayConfigPath(),
    baseUrl,
    claude: {
      apiKey: claudeKey,
      baseUrl: claudeBaseUrl,
      requireGateway: process.env.OPL_CLAUDE_ALLOW_NON_GATEWAY !== '1',
    },
    gemini: {
      apiKey: geminiKey,
      baseUrl: geminiBaseUrl,
    },
    openai: {
      apiKey: openaiKey,
      baseUrl: openaiBaseUrl,
    },
  };
}

/**
 * Resolve OPL Gateway environment overrides and extra CLI flags per backend.
 * Mirrors opl-dsh's adapter conventions (especially fail-closed OPL Gateway enforcement for Claude Code).
 */
export function resolveBackendGatewayOverrides(backendId) {
  const cfg = resolveGatewayConfig();

  if (backendId === 'claude') {
    if (cfg.claude.requireGateway && (!cfg.claude.apiKey || !cfg.claude.baseUrl)) {
      throw new Error(
        `Claude Code (claude) requires an OPL Gateway API key (fail-closed to avoid personal claude.ai billing). ` +
          `Set OPL_GATEWAY_CLAUDE_API_KEY or configure "claude_api_key" in ${cfg.configPath}.`,
      );
    }
    if (!cfg.claude.apiKey) return { env: {}, extraArgs: [] };
    return {
      env: {
        ANTHROPIC_API_KEY: cfg.claude.apiKey,
        ANTHROPIC_BASE_URL: cfg.claude.baseUrl,
        CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1',
      },
      extraArgs: [],
    };
  }

  if (backendId === 'agy') {
    if (!cfg.gemini.apiKey) {
      // Inherits user's Antigravity Desktop / CLI configuration
      return { env: {}, extraArgs: [] };
    }
    return {
      env: {
        GEMINI_API_KEY: cfg.gemini.apiKey,
        GOOGLE_GEMINI_BASE_URL: cfg.gemini.baseUrl,
        AGY_CLI_DISABLE_AUTO_UPDATE: 'true',
      },
      extraArgs: ['--settings', '{"modelProvider":"gemini"}'],
    };
  }

  if (backendId === 'codex') {
    if (!cfg.openai.apiKey) {
      // Inherits ~/.codex/config.toml + macOS Keychain configured via opl-dsh
      return { env: {}, extraArgs: [] };
    }
    return {
      env: {
        OPENAI_API_KEY: cfg.openai.apiKey,
        OPENAI_BASE_URL: cfg.openai.baseUrl,
      },
      extraArgs: [],
    };
  }

  // dsh natively uses its own ~/.dsh OPL Gateway credentials
  return { env: {}, extraArgs: [] };
}

export function inspectGatewayConfig() {
  const cfg = resolveGatewayConfig();
  return {
    config_path: cfg.configPath,
    config_exists: fs.existsSync(cfg.configPath),
    default_base_url: cfg.baseUrl,
    claude_gateway_ready: Boolean(cfg.claude.apiKey && cfg.claude.baseUrl),
    claude_base_url: cfg.claude.baseUrl,
    agy_gateway_override: Boolean(cfg.gemini.apiKey),
    agy_base_url: cfg.gemini.baseUrl,
    codex_gateway_override: Boolean(cfg.openai.apiKey),
    codex_note: 'Inherits ~/.codex/config.toml + Keychain (configured via opl-dsh) when override is unset',
    dsh_note: 'Inherits ~/.dsh OPL Gateway account natively',
  };
}
