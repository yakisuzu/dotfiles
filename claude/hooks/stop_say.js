#!/usr/bin/env node

const fs = require('fs');
const { spawnSync } = require('child_process');
const os = require('os');
const path = require('path');

// デバッグログファイル (1MB 超えたらローテーション)
const logFile = path.join(os.homedir(), 'claude_hook_debug.log');
const MAX_LOG_SIZE = 1024 * 1024;
try {
  if (fs.existsSync(logFile) && fs.statSync(logFile).size > MAX_LOG_SIZE) {
    fs.renameSync(logFile, `${logFile}.old`);
  }
} catch (e) {
  // ローテーション失敗は無視して追記を続ける
}
const log = (msg) => {
  const timestamp = new Date().toISOString();
  fs.appendFileSync(logFile, `[${timestamp}] ${msg}\n`);
};

log('=== Hook script started ===');

// stdin からJSONを読み取る
let inputData = '';
process.stdin.on('data', (chunk) => {
  inputData += chunk;
  log(`Received data chunk: ${chunk.length} bytes`);
});

process.stdin.on('end', () => {
  if (process.env.CLAUDE_SAY_ENABLED !== 'true') {
    log('Speech disabled by CLAUDE_SAY_ENABLED');
    return;
  }
  if (process.env.TTS_WRAP_ACTIVE === '1') {
    log('Skipping because TTS_WRAP_ACTIVE=1');
    return;
  }

  try {
    log(`Total input data: ${inputData.length} bytes`);
    const input = JSON.parse(inputData);
    log(`Parsed input JSON: ${JSON.stringify(input, null, 2)}`);

    // transcript_path を取得
    const transcriptPath = input.transcript_path;
    if (!transcriptPath) {
      log('ERROR: transcript_path not found in input');
      console.error('transcript_path not found in input');
      process.exit(1);
    }
    log(`transcript_path: ${transcriptPath}`);

    // チルダを展開
    const expandedPath = transcriptPath.replace(/^~/, process.env.HOME);
    log(`Expanded path: ${expandedPath}`);

    // JSONLファイルを読み込み（worktree環境ではパスにフォールバック）
    let actualPath = expandedPath;
    if (!fs.existsSync(actualPath)) {
      // worktreeパスから元のプロジェクトパスを導出して試行
      const fallbackPath = actualPath.replace(/--claude-worktrees-[^/]+/, '');
      log(`Worktree path not found, trying fallback: ${fallbackPath}`);
      if (fallbackPath !== actualPath && fs.existsSync(fallbackPath)) {
        actualPath = fallbackPath;
      } else {
        log(`Transcript file not found: ${expandedPath}`);
        process.exit(0);
      }
    }

    const content = fs.readFileSync(actualPath, 'utf-8');
    log(`Read transcript file: ${content.length} bytes`);
    const lines = content.trim().split('\n').filter(line => line.length > 0);
    log(`Total lines: ${lines.length}`);

    // 最後のassistantメッセージを探す
    let lastAssistantText = '';
    log('Searching for assistant messages...');

    for (let i = lines.length - 1; i >= 0; i--) {
      try {
        const entry = JSON.parse(lines[i]);

        // message オブジェクトをチェック
        if (entry.message && entry.message.role === 'assistant' && Array.isArray(entry.message.content)) {
          log(`Found assistant message at line ${i}, content items: ${entry.message.content.length}`);
          // content配列からtype: "text"のものを抽出
          for (const item of entry.message.content) {
            log(`  Content item type: ${item.type}`);
            if (item.type === 'text' && item.text) {
              lastAssistantText = item.text;
              log(`  Found text content: ${item.text.substring(0, 100)}...`);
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

    log(`Last assistant text found: ${lastAssistantText ? 'YES' : 'NO'} (length: ${lastAssistantText.length})`);

    // テキストが見つかった場合は wrap層LLM 経由の tts-say で読み上げ
    if (lastAssistantText && lastAssistantText.trim().length > 0) {
      const realScriptDir = path.dirname(fs.realpathSync(__filename));
      const localTtsSay = path.resolve(realScriptDir, '../../bin/tts-say');
      const command = fs.existsSync(localTtsSay) ? localTtsSay : 'tts-say';

      log(`Executing ${command} --source claude - (raw length: ${lastAssistantText.length})`);
      const result = spawnSync(command, ['--source', 'claude', '-'], {
        input: lastAssistantText,
        encoding: 'utf-8',
        stdio: ['pipe', 'inherit', 'inherit'],
      });
      log(`${command} command exit code: ${result.status}`);
      if (result.error) {
        log(`${command} command error: ${result.error.message}`);
      }
    } else {
      log('No assistant text found, skipping tts-say command');
    }

    log('=== Hook script completed successfully ===');

  } catch (error) {
    log(`ERROR: ${error.message}`);
    log(`Stack trace: ${error.stack}`);
    console.error('Error processing transcript:', error.message);
    process.exit(1);
  }
});

// エラーハンドリング
process.stdin.on('error', (error) => {
  log(`ERROR reading stdin: ${error.message}`);
  console.error('Error reading stdin:', error.message);
  process.exit(1);
});
