import FormData from 'form-data';
import makeWASocket, {
  useMultiFileAuthState,
  DisconnectReason,
  fetchLatestWaWebVersion,
  downloadContentFromMessage
} from '@whiskeysockets/baileys';
import { exec } from 'child_process';
import { promisify } from 'util';
import fs from 'fs';
import path from 'path';
import pino from 'pino';
import http from 'http';

const execAsync = promisify(exec);

// ── Config ──────────────────────────────────────────────────────
const THROWAWAY_NUMBER = process.env.THROWAWAY_NUMBER || '';
const ALLOWED_NUMBER   = process.env.ALLOWED_NUMBER   || '';
const WORKING_DIR      = process.env.WORKING_DIR      || process.env.HOME;
const MAX_HISTORY      = 20;
const CLAUDE_TIMEOUT   = 720_000; // 12 min
const TRIGGER_PORT     = parseInt(process.env.TRIGGER_PORT || '3001');

const HISTORY_FILE = path.join(WORKING_DIR, '.agent-history.json');
const AUTH_DIR     = path.join(WORKING_DIR, '.agent-auth');
const logger       = pino({ level: 'silent' });

let messageQueue = [];
let isProcessing  = false;
let activeSock    = null;

// ── History ─────────────────────────────────────────────────────
function loadHistory() {
  try { return fs.existsSync(HISTORY_FILE) ? JSON.parse(fs.readFileSync(HISTORY_FILE, 'utf-8')) : []; }
  catch { return []; }
}
function saveHistory(h) { fs.writeFileSync(HISTORY_FILE, JSON.stringify(h, null, 2)); }
function addToHistory(role, content) {
  const h = loadHistory();
  h.push({ role, content, ts: new Date().toISOString() });
  while (h.length > MAX_HISTORY) h.shift();
  saveHistory(h);
}

// ── Prompt ──────────────────────────────────────────────────────
function buildPrompt(message) {
  const h = loadHistory();
  let p = '';
  if (h.length > 0) {
    p += 'Recent conversation:\n\n';
    for (const m of h) p += `${m.role === 'user' ? 'Me' : 'Claude'}: ${m.content}\n\n`;
    p += '---\n\n';
  }
  return p + `New message: ${message}`;
}

// ── Claude ──────────────────────────────────────────────────────
async function callClaude(message) {
  const prompt = buildPrompt(message).replace(/'/g, "'\\''");
  const cmd = `cd '${WORKING_DIR}' && claude --dangerously-skip-permissions -p '${prompt}'`;
  try {
    const { stdout } = await execAsync(cmd, {
      timeout: CLAUDE_TIMEOUT,
      maxBuffer: 10 * 1024 * 1024,
      env: { ...process.env },
      shell: '/bin/bash',
    });
    return stdout.trim() || '(No response)';
  } catch (e) {
    if (e.killed) return 'Timed out (12 min). Try a smaller task.';
    return `Error: ${e.message.slice(0, 300)}`;
  }
}

// ── Queue ───────────────────────────────────────────────────────
async function processQueue(sock) {
  if (isProcessing || messageQueue.length === 0) return;
  isProcessing = true;
  const { jid, text } = messageQueue.shift();
  try {
    await sock.sendPresenceUpdate('composing', jid);
    console.log(`→ "${text.slice(0, 80)}"`);
    addToHistory('user', text);
    const response = await callClaude(text);
    addToHistory('assistant', response);
    for (const chunk of (response.match(/[\s\S]{1,4000}/g) || [response])) {
      await sock.sendMessage(jid, { text: chunk });
    }
    console.log(`✓ Replied (${response.length} chars)`);
  } catch (e) {
    console.error('Error:', e.message);
    try { await sock.sendMessage(jid, { text: `Error: ${e.message}` }); } catch {}
  }
  await sock.sendPresenceUpdate('paused', jid).catch(() => {});
  isProcessing = false;
  processQueue(sock);
}

// ── Voice Transcription ─────────────────────────────────────────
async function transcribeAudio(msg) {
  const OPENAI_KEY = process.env.OPENAI_API_KEY;
  if (!OPENAI_KEY) return null;
  try {
    const stream = await downloadContentFromMessage(msg.message.audioMessage, 'audio');
    let buffer = Buffer.from([]);
    for await (const chunk of stream) buffer = Buffer.concat([buffer, chunk]);
    if (buffer.length < 100) return null;

    const tmpOgg = `/tmp/voice-${Date.now()}.ogg`;
    const tmpMp3 = `/tmp/voice-${Date.now()}.mp3`;
    fs.writeFileSync(tmpOgg, buffer);
    await execAsync(`ffmpeg -i ${tmpOgg} -y ${tmpMp3} 2>/dev/null`);
    fs.unlinkSync(tmpOgg);

    const { stdout } = await execAsync(
      `curl -s https://api.openai.com/v1/audio/transcriptions ` +
      `-H "Authorization: Bearer ${OPENAI_KEY}" ` +
      `-F file="@${tmpMp3}" -F model="whisper-1"`
    );
    fs.unlinkSync(tmpMp3);

    const data = JSON.parse(stdout);
    if (data.error) { console.error('Whisper error:', data.error.message); return null; }
    return data.text || null;
  } catch (e) {
    console.error('Transcription error:', e.message);
    return null;
  }
}

// ── Extract text ─────────────────────────────────────────────────
function extractText(msg) {
  const m = msg.message;
  if (!m) return null;
  return m.conversation
    || m.extendedTextMessage?.text
    || (m.imageMessage?.caption ? `[image] ${m.imageMessage.caption}` : null)
    || (m.documentMessage ? `[doc: ${m.documentMessage.fileName}]` : null)
    || null;
}

// ── Scheduled Trigger ────────────────────────────────────────────
async function triggerMessage(prompt) {
  if (!activeSock) { console.log('⏰ Skipped — not connected'); return 'Not connected'; }
  const jid = ALLOWED_NUMBER + '@s.whatsapp.net';
  try {
    addToHistory('user', prompt);
    const response = await callClaude(prompt);
    if (response.trim().toUpperCase() === 'SILENT') {
      console.log('⏰ SILENT');
      return 'SILENT';
    }
    addToHistory('assistant', response);
    for (const chunk of (response.match(/[\s\S]{1,4000}/g) || [response])) {
      await activeSock.sendMessage(jid, { text: chunk });
    }
    console.log(`⏰ Triggered (${response.length} chars)`);
    return response;
  } catch (e) {
    console.error('⏰ Error:', e.message);
    return `Error: ${e.message}`;
  }
}

// ── HTTP Trigger Server ──────────────────────────────────────────
const triggerServer = http.createServer(async (req, res) => {
  if (req.method === 'POST' && req.url === '/trigger') {
    let body = '';
    req.on('data', chunk => { body += chunk; });
    req.on('end', async () => {
      try {
        const { prompt } = JSON.parse(body);
        if (!prompt) { res.writeHead(400); res.end('Missing prompt'); return; }
        const result = await triggerMessage(prompt);
        res.writeHead(200, { 'Content-Type': 'text/plain' });
        res.end(result);
      } catch (e) { res.writeHead(500); res.end(`Error: ${e.message}`); }
    });
  } else { res.writeHead(404); res.end('Not found'); }
});

triggerServer.listen(TRIGGER_PORT, '127.0.0.1', () => {
  console.log(`⏰ Trigger server: http://127.0.0.1:${TRIGGER_PORT}/trigger`);
});

// ── Connect ──────────────────────────────────────────────────────
async function start() {
  console.log('\n🤖 Starting AI Chief of Staff...');

  let version;
  try {
    const result = await fetchLatestWaWebVersion({});
    version = result.version;
  } catch {
    version = [2, 3000, 1040070129];
  }
  console.log(`   WA version: ${version}`);

  const { state, saveCreds } = await useMultiFileAuthState(AUTH_DIR);

  const sock = makeWASocket({
    version,
    auth: state,
    browser: ['Chrome (Linux)', '', ''],
    logger,
  });

  sock.ev.on('creds.update', saveCreds);

  sock.ev.on('connection.update', async ({ connection, lastDisconnect, qr }) => {
    if (qr) {
      console.log('\n📱 Scan this QR code on your agent\'s WhatsApp:');
      console.log(`   https://api.qrserver.com/v1/create-qr-code/?size=300x300&data=${encodeURIComponent(qr)}\n`);
    }
    if (connection === 'open') {
      activeSock = sock;
      console.log(`✅ Connected! Listening for ${ALLOWED_NUMBER || 'all numbers'}...\n`);
    }
    if (connection === 'close') {
      const code = lastDisconnect?.error?.output?.statusCode;
      if (code === DisconnectReason.loggedOut) {
        console.log('Logged out. Delete .agent-auth/ and restart to re-pair.');
      } else {
        console.log(`Disconnected (${code}). Reconnecting in 3s...`);
        setTimeout(start, 3000);
      }
    }
  });

  sock.ev.on('messages.upsert', async ({ messages, type }) => {
    if (type !== 'notify') return;
    for (const msg of messages) {
      if (msg.key.fromMe) continue;
      if (msg.key.remoteJid?.endsWith('@g.us')) continue;

      const sender = (msg.key.senderPn || msg.key.remoteJid || '')
        .replace('@s.whatsapp.net', '').replace('@lid', '');
      if (ALLOWED_NUMBER && sender !== ALLOWED_NUMBER) continue;

      let text = extractText(msg);
      if (!text && msg.message?.audioMessage) {
        console.log('🎤 Transcribing voice note...');
        text = await transcribeAudio(msg);
        if (!text) {
          await sock.sendMessage(msg.key.remoteJid, {
            text: "Couldn't transcribe that voice note. Try again or type it."
          });
          continue;
        }
        console.log(`🎤 Transcribed: "${text.slice(0, 100)}"`);
      }
      if (!text) continue;

      console.log(`📩 ${sender}: ${text.slice(0, 100)}`);

      if (['clear history', 'new task'].includes(text.toLowerCase())) {
        saveHistory([]);
        await sock.sendMessage(msg.key.remoteJid, { text: '🔄 History cleared.' });
        continue;
      }

      messageQueue.push({ jid: msg.key.remoteJid, text });
      processQueue(sock);
    }
  });
}

// ── Go ───────────────────────────────────────────────────────────
if (!THROWAWAY_NUMBER) {
  console.error('❌ THROWAWAY_NUMBER env var not set. Check your .env file.');
  process.exit(1);
}
start().catch(e => { console.error('Fatal:', e); process.exit(1); });
