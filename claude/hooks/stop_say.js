#!/usr/bin/env node

const fs = require('fs');
const { spawnSync } = require('child_process');
const os = require('os');
const path = require('path');

const log = (event) => {
  if (process.env.TTS_LOG_FILE) {
    try {
      fs.appendFileSync(process.env.TTS_LOG_FILE, new Date().toISOString() + ' cc-say ' + event + '\n',
        { mode: 0o600, flag: fs.constants.O_APPEND | fs.constants.O_CREAT | fs.constants.O_WRONLY | fs.constants.O_NOFOLLOW });
    } catch {}
  }
};

process.stdin.setEncoding('utf8');
let inputData = '';
process.stdin.on('data', (chunk) => {
  inputData += chunk;
});

process.stdin.on('end', () => {
  if (process.env.CLAUDE_SAY_ENABLED !== 'true') {
    return;
  }
  if (process.env.TTS_WRAP_ACTIVE === '1') {
    return;
  }

  try {
    const input = JSON.parse(inputData);

    // transcript_path を取得
    const transcriptPath = input.transcript_path;
    if (!transcriptPath) {
      process.exit(1);
    }

    // チルダを展開
    const expandedPath = transcriptPath.replace(/^~/, process.env.HOME);

    // JSONLファイルを読み込み（worktree環境ではパスにフォールバック）
    let actualPath = expandedPath;
    if (!fs.existsSync(actualPath)) {
      // worktreeパスから元のプロジェクトパスを導出して試行
      const fallbackPath = actualPath.replace(/--claude-worktrees-[^/]+/, '');
      if (fallbackPath !== actualPath && fs.existsSync(fallbackPath)) {
        actualPath = fallbackPath;
      } else {
        process.exit(0);
      }
    }

    const content = fs.readFileSync(actualPath, 'utf-8');
    const lines = content.trim().split('\n').filter(line => line.length > 0);

    // 最後のassistantメッセージを探す
    let lastAssistantText = '';

    for (let i = lines.length - 1; i >= 0; i--) {
      try {
        const entry = JSON.parse(lines[i]);

        // message オブジェクトをチェック
        if (entry.message && entry.message.role === 'assistant' && Array.isArray(entry.message.content)) {
          // content配列からtype: "text"のものを抽出
          for (const item of entry.message.content) {
            if (item.type === 'text' && item.text) {
              lastAssistantText = item.text;
              break;
            }
          }

          if (lastAssistantText) {
            break;
          }
        }
      } catch (e) {
        // JSONパースエラーは無視して次の行へ
        continue;
      }
    }

    // テキストが見つかった場合は wrap層LLM 経由の tts-say で読み上げ
    if (lastAssistantText && lastAssistantText.trim().length > 0) {
      const realScriptDir = path.dirname(fs.realpathSync(__filename));
      const localTtsSay = path.resolve(realScriptDir, '../../bin/tts-say');
      const command = fs.existsSync(localTtsSay) ? localTtsSay : 'tts-say';

      const result = spawnSync(command, ['--source', 'claude', '-'], {
        input: lastAssistantText,
        encoding: 'utf-8',
        stdio: ['pipe', 'ignore', 'ignore'],
      });
      log(result.status === 0 ? 'sent' : 'failed');
      if (result.status !== 0) process.exitCode = 1;
    } else {
      log('empty');
    }

  } catch {
    log('invalid-input');
    process.exit(1);
  }
});

// エラーハンドリング
process.stdin.on('error', () => {
  log('stdin-error');
  process.exit(1);
});
