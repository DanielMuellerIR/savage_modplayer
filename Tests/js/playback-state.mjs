// Regressionen fuer Titelwechsel, asynchronen Stop und echte Song-Endereignisse.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { ModPlayer, parseModBuffer } from '../../modplayer.js';

const source = readFileSync(new URL('../../mod-player-worklet.js', import.meta.url), 'utf8');
class Processor {
  constructor() { this.messages = []; this.port = { postMessage: m => this.messages.push(m) }; }
}
let Worklet;
new Function('AudioWorkletProcessor', 'registerProcessor', source)(Processor, (_, type) => { Worklet = type; });
function module() {
  const bytes = new Uint8Array(2108);
  bytes[950] = 1;
  bytes.set([77, 46, 75, 46], 1080);
  return parseModBuffer(bytes.buffer, 'synthetic.mod');
}
const mod = module();
const worklet = new Worklet();
worklet.play(mod, 8000);
worklet.channels[0].playing = true;
worklet.channels[0].instrument = { pcm: [1, 1], length: 2 };
worklet.patternDelay = 4;
worklet.patternDelayCounter = 2;
worklet.positionJump = 9;
worklet.play(mod, 8000);
worklet.publishRow = true;
worklet.nextRow();
assert.equal(worklet.channels[0].playing, false, 'Neuer Titel darf keine alte Stimme erben');
assert.equal(worklet.patternDelayCounter, 0);
assert.equal(worklet.position, 0);
assert.equal(worklet.messages.at(-1).songEnded, false);
worklet.rowIndex = 63;
worklet.patternLoopRow = 0;
worklet.nextRow();
assert.equal(worklet.messages.at(-1).songEnded, false, 'E6-Loop ist kein Songende');
worklet.rowIndex = 63;
worklet.nextRow();
assert.equal(worklet.messages.at(-1).songEnded, true, 'Natuerlicher Ein-Order-Wrap ist Songende');
worklet.rowIndex = 0;
worklet.positionJump = 0;
worklet.patternBreak = 2;
worklet.nextRow();
assert.equal(worklet.position, 0);
assert.equal(worklet.rowIndex, 2, 'B00+D02 darf nicht in die naechste Order springen');
assert.equal(worklet.messages.at(-1).songEnded, false, 'Vorwaertssprung innerhalb der Order ist kein Songende');

const player = new ModPlayer();
const messages = [];
let finishSetup;
player.mod = mod;
player.setupAudio = () => new Promise(resolve => { finishSetup = () => {
  player.worklet = { port: { postMessage: m => messages.push(m) } };
  player.audio = { sampleRate: 8000 };
  resolve();
}; });
player.resumeContext = () => {};
player.tryResumeContext = async () => {};
const pending = player.play();
player.stop();
finishSetup();
assert.equal(await pending, false);
assert.equal(player.playing, false);
assert.equal(messages.some(m => m.type === 'play'), false, 'Stop muss wartenden Start entwerten');
player.setupAudio = async () => {};
let finishResume;
player.tryResumeContext = () => new Promise(resolve => { finishResume = resolve; });
const suspended = player.play();
await Promise.resolve();
player.stop();
finishResume();
assert.equal(await suspended, false, 'Stop gilt auch waehrend Audio-Resume');
console.log('Wiedergabezustand: alle Regressionen bestanden.');

// Der echte UI-Ladepfad laeuft mit kleinen DOM-Ersatzobjekten; die Dateileser
// bleiben steuerbar, damit die Reihenfolge unabhaengig vom Rechner reproduziert wird.
const appSource = readFileSync(new URL('../../src/app.js', import.meta.url), 'utf8');
const pickerSource = appSource.slice(appSource.indexOf("fileInput.addEventListener('change'"), appSource.indexOf("volumeSlider.addEventListener('input'"));
const loadSource = appSource.slice(appSource.indexOf('async function loadFile('), appSource.indexOf('// HTML-Escaping'));
const clickSource = appSource.slice(appSource.indexOf("playBtn.addEventListener('click'"), appSource.indexOf('// Drag/Klick auf der Timeline'));
const dropSource = appSource.slice(appSource.indexOf("window.addEventListener('drop'"), appSource.indexOf('// Sammelt alle Files'));
const playingUISource = appSource.slice(appSource.indexOf('function setPlayingUI('), appSource.indexOf('// Verbindet die Worklet-Events'));
const callbackSource = appSource.slice(appSource.indexOf('function setUpPlayerCallbacks()'), appSource.indexOf('function renderInstruments()'));
const localizationSource = readFileSync(new URL('../../src/localization.js', import.meta.url), 'utf8');
const createUI = new Function('parseModBuffer', `
  ${localizationSource}
  const messages = webMessages(['en-US']);
  let currentMod = null, currentFile = null, currentPosition = 0, currentRow = 0;
  let loadRevision = 0, playRequested = false;
  const modList = [], WORKLET_BLOB_URL = 'test';
  const titleEl = {}, statusName = {}, statusFile = {}, positionScrubber = {};
  const playBtn = { disabled: true, addEventListener(_, fn) { this.click = fn; } };
  const fileInput = { addEventListener(_, fn) { this.change = fn; } };
  const folderInput = { addEventListener(_, fn) { this.change = fn; } };
  let selectedFile = null, playingUI = false, error = null, dragHintVisible = true;
  const rowsContainer = { querySelector(selector) { return selector === '.error' && error; } };
  const player = {
    playing: false, mod: null, stop() { this.playing = false; },
    setMod(mod) { this.mod = mod; },
    prepareAudioForGesture: async () => {}, resumeContext() {},
    play: async function() { this.playing = true; return true; }, setPosition() {}
  };
  const window = { addEventListener(_, fn) { this.drop = fn; } };
  const playerEl = { classList: { remove() { dragHintVisible = false; } } };
  let dragDepth = 0;
  async function collectDroppedFiles(dt) { return dt.collect(); }
  function isModName(name) { return name.endsWith('.mod'); }
  function addMods(files) { for (const file of files) modList.push({name: file.name, file}); }
  let playerCallbacksConfigured = false;
  const playlistMode = { checked: true }, statusRow = {}, posDisplay = {}, statusBpm = {}, statusSpeed = {};
  const vuTargets = [0, 0, 0, 0];
  player.watchRows = fn => { player.rowCallback = fn; };
  player.watchLevels = () => {};
  player.watchStop = () => {};
  function updateActiveRow() {}
  ${callbackSource}
  function renderInstruments() {}
  function renderPattern() { error = null; }
  function syncModSelectSelection(file) { selectedFile = file; }
  const statusState = {style: {}}, footerState = {style: {}};
  ${playingUISource.replace('{', '{ playingUI = isPlaying;')}
  function showError(message) { error = message; }
  ${loadSource}
  ${pickerSource}
  ${clickSource}
  ${dropSource}
  return { drop: window.drop, fileInput, folderInput, loadFile, modList, playBtn, player,
    state: () => ({currentFile, selectedFile, playingUI, error, dragHintVisible}) };
`);
const failedAudio = createUI(parseModBuffer);
failedAudio.player.prepareAudioForGesture = () => { throw new Error('AudioContext nicht verfügbar'); };
await failedAudio.drop({ preventDefault() {}, dataTransfer: {
  collect: () => { throw new Error('Drop hätte nach Audiofehler abbrechen müssen'); }, files: []
} });
assert.equal(failedAudio.state().playingUI, false);
assert.equal(failedAudio.state().dragHintVisible, false);
assert.match(failedAudio.state().error, /AudioContext nicht verfügbar/);
assert.equal(failedAudio.playBtn.disabled, true);

const rejectedAudio = createUI(parseModBuffer);
let rejectAudio, finishRejectedCollection;
rejectedAudio.player.prepareAudioForGesture = () => new Promise((_, reject) => { rejectAudio = reject; });
const rejectedDrop = rejectedAudio.drop({ preventDefault() {}, dataTransfer: {
  collect: () => new Promise(resolve => { finishRejectedCollection = resolve; }), files: []
} });
rejectAudio(new Error('Worklet nicht verfügbar'));
await Promise.resolve();
assert.equal(rejectedAudio.state().playingUI, false, 'Audiofehler setzt die UI schon vor Ende der Ordnersuche zurück');
assert.match(rejectedAudio.state().error, /Worklet nicht verfügbar/);
finishRejectedCollection([]);
await rejectedDrop;

const emptyDrop = createUI(parseModBuffer);
emptyDrop.player.prepareAudioForGesture = () => new Promise((_, reject) => { rejectAudio = reject; });
await emptyDrop.drop({ preventDefault() {}, dataTransfer: { collect: async () => [], files: [] } });
rejectAudio(new Error('Verspäteter Audiofehler'));
await new Promise(setImmediate);
assert.equal(emptyDrop.state().error, null, 'Abgeschlossener leerer Drop erhält keine verspätete Meldung');

const fresh = createUI(parseModBuffer);
let finishFirstDrop;
const firstDrop = fresh.drop({ preventDefault() {}, dataTransfer: {
  collect: () => new Promise(resolve => { finishFirstDrop = resolve; }), files: []
} });
assert.equal(fresh.playBtn.disabled, false, 'Erster wartender Drop bietet bedienbares Stop');
await fresh.playBtn.click();
assert.equal(fresh.playBtn.disabled, true, 'Abbruch ohne Modul stellt deaktiviertes Play wieder her');
finishFirstDrop([{name: 'first.mod', arrayBuffer: async () => { throw new Error('Alter Drop gelesen'); }}]);
await firstDrop;
assert.equal(fresh.player.playing, false, 'Erster Drop darf nach Abbruch nicht starten');
assert.equal(fresh.state().currentFile, null);
const ui = createUI(parseModBuffer);
const fileData = new Uint8Array(2108); fileData[950] = 1; fileData.set([77,46,75,46], 1080);
for (const picker of ['fileInput', 'folderInput']) {
  const ui = createUI(parseModBuffer);
  const realPlayer = new ModPlayer();
  let audioAttempts = 0;
  realPlayer.resumeContext = () => {
    audioAttempts++;
    throw new Error('AudioContext gesperrt');
  };
  ui.player.prepareAudioForGesture = realPlayer.prepareAudioForGesture.bind(realPlayer);
  const fixture = { name: 'picked.mod', size: fileData.length, arrayBuffer: async () => fileData.buffer };
  const selection = ui[picker].change({ target: { files: [fixture] } });
  assert.equal(audioAttempts, 1, 'Audio startet noch in der Picker-Geste');
  await selection;
  assert.match(ui.state().error, /AudioContext gesperrt/);
  assert.equal(ui.state().currentFile, fixture, 'Der ausgewählte Titel bleibt für einen erneuten Start verfügbar');
  assert.equal(ui.state().playingUI, false);
  assert.equal(audioAttempts, 1, 'Ein fehlgeschlagener AudioContext wird in derselben Aktion nicht zweimal gestartet');
  await ui.playBtn.click();
  assert.equal(ui.state().playingUI, true);
  assert.equal(ui.state().error, null, 'Erfolgreicher Neustart stellt das Pattern ohne Positionswechsel wieder her');
}
let finishRead;
const older = { name: 'same.mod', size: 2108, arrayBuffer: () => new Promise(resolve => { finishRead = resolve; }) };
const newer = { name: 'same.mod', size: 2110, arrayBuffer: async () => fileData.buffer };
ui.modList.push({ name: older.name, file: older }, { name: newer.name, file: newer });
const oldLoad = ui.loadFile(older);
await ui.loadFile(newer);
finishRead(fileData.buffer);
await oldLoad;
assert.equal(ui.state().currentFile, newer, 'Spaeter beendetes Lesen darf neuere Auswahl nicht ersetzen');
assert.equal(ui.state().selectedFile, newer, 'Gleicher Dateiname darf keine andere Datei markieren');
let finishAudio;
const waitingAudio = new Promise(resolve => { finishAudio = resolve; });
const waitingLoad = ui.loadFile(newer, { audioReady: waitingAudio });
await Promise.resolve();
await ui.playBtn.click();
finishAudio();
await waitingLoad;
assert.equal(ui.player.playing, false, 'UI-Stop entwertet wartendes Autoplay');
assert.equal(ui.state().playingUI, false);
console.log('UI-Ladepfad: Reihenfolge, Dateiidentitaet und Stop bestanden.');

const previousWindow = globalThis.window;
const previousNode = globalThis.AudioWorkletNode;
try {
  globalThis.window = { location: { href: 'http://localhost/' } };
  globalThis.AudioWorkletNode = class {
    constructor() { this.port = { postMessage() {} }; }
    connect(gain) { return gain; }
  };
  const gainPlayer = new ModPlayer();
  gainPlayer.audio = {
    state: 'running', destination: {}, audioWorklet: { addModule: async () => {} },
    createBuffer() { return {}; },
    createBufferSource() { return { connect() {}, start() {} }; },
    createGain() { return { gain: { value: 1 }, connect() {} }; }
  };
  gainPlayer.setVolume(0.3);
  await gainPlayer.setupAudio();
  assert.equal(gainPlayer.gain.gain.value, 0.09, 'Erster Graph nutzt dieselbe Lautstaerkekurve wie spaetere Aenderungen');
} finally {
  globalThis.window = previousWindow;
  globalThis.AudioWorkletNode = previousNode;
}
console.log('Audio-Graph: initialer Lautstaerkepegel bestanden.');


// Die Auftragsrevision muss schon während der Verzeichnis-/Provider-Sammlung gelten.
let finishCollection;
const delayedDrop = ui.drop({ preventDefault() {}, dataTransfer: {
  collect: () => new Promise(resolve => { finishCollection = resolve; }), files: []
} });
await ui.loadFile(newer);
finishCollection([older]);
await delayedDrop;
assert.equal(ui.state().currentFile, newer, 'Alter Drop darf neuere Dateiauswahl nicht ersetzen');
let rejectCollection;
const stoppedDrop = ui.drop({ preventDefault() {}, dataTransfer: {
  collect: () => new Promise((_, reject) => { rejectCollection = reject; }), files: [older]
} });
await ui.playBtn.click();
rejectCollection(new Error('Provider fehlgeschlagen'));
await stoppedDrop;
assert.equal(ui.player.playing, false, 'Stop muss auch den Drop-Fallback entwerten');
assert.equal(ui.state().currentFile, newer);

const transport = new ModPlayer();
transport.mod = mod;
transport.worklet = { port: { postMessage() {} } };
transport.audio = { sampleRate: 8000 };
transport.setupAudio = async () => {};
transport.resumeContext = () => {};
transport.tryResumeContext = async () => {};
let delivered = 0;
transport.watchRows(() => ++delivered);
await transport.play();
const oldRevision = transport.playRevision;
transport.stop();
transport.onMessage({data: {type: 'row', playRevision: oldRevision, songEnded: true}});
assert.equal(delivered, 0, 'Nach Stop eintreffendes Songende darf nicht ausliefern');
await transport.play();
transport.onMessage({data: {type: 'row', playRevision: oldRevision, songEnded: true}});
assert.equal(delivered, 0, 'Altes Songende darf den neu gestarteten Titel nicht überspringen');
transport.onMessage({data: {type: 'row', playRevision: transport.playRevision, songEnded: true}});
assert.equal(delivered, 1, 'Aktuelles Songende wird weiterhin ausgeliefert');
const notes = [];
transport.watchNotes(({note}) => notes.push(note));
for (const period of [856, 428, 214, 0, -1]) {
  transport.onMessage({data: {type: 'note', period, playRevision: transport.playRevision}});
}
assert.deepEqual(notes, [0, 12, 24, null, undefined]);
worklet.onmessage({data: {type: 'play', mod, sampleRate: 8000, playRevision: 77}});
worklet.nextRow();
assert.equal(worklet.messages.at(-1).playRevision, 77, 'Worklet muss die Startidentität zurückgeben');
console.log('Drop-Aufträge und veraltete Worklet-Ereignisse: Regressionen bestanden.');

const third = {name: 'next.mod', size: 2108, arrayBuffer: async () => fileData.buffer};
ui.modList.push({name: third.name, file: third});
await ui.loadFile(newer);
ui.player.rowCallback(0, 63, 125, 6, true);
for (let tick = 0; tick < 10; tick++) await Promise.resolve();
assert.equal(ui.state().currentFile, third, 'Aktuelles Songende muss Auto-Next weiterhin starten');
assert.equal(ui.player.playing, true);
console.log('UI-Songende: Auto-Next bleibt nach erfolgreichem Start aktiv.');

// Den echten UI-Zustandswechsel mit zuvor gemeldeten Pegeln ausführen.
const setUI = appSource.slice(appSource.indexOf('function setPlayingUI('),
  appSource.indexOf('// Verbindet die Worklet-Events', appSource.indexOf('function setPlayingUI(')));
const levels = [0.8, 0.4, 0.2, 1];
new Function('messages', 'currentMod', 'vuTargets', 'playBtn', 'statusState', 'footerState', 'statusBpm', 'statusSpeed',
  setUI + '\nsetPlayingUI(false);')(new Function(localizationSource + "\nreturn webMessages(['en']);")(), null, levels, {}, {style:{}}, {style:{}}, {}, {});
assert.deepEqual(levels, [0, 0, 0, 0], 'Stop muss VU-Zielpegel zurücksetzen');

// URL-Wechsel entwertet auch den Aufbau des Graphen, nicht nur play().
for (const oldFirst of [true, false]) {
  const previousFetch = globalThis.fetch;
  const previousWindow = globalThis.window;
  const previousNode = globalThis.AudioWorkletNode;
  try {
    const completions = [], nodes = [];
    globalThis.fetch = async () => ({ ok: true, arrayBuffer: async () => fileData.buffer });
    globalThis.window = { location: { href: 'http://localhost/' } };
    globalThis.AudioWorkletNode = class {
      constructor() {
        this.messages = [];
        this.port = { postMessage: message => this.messages.push(message) };
        nodes.push(this);
      }
      connect(gain) { this.connected = true; return gain; }
      disconnect() { this.connected = false; }
    };
    const switching = new ModPlayer();
    switching.audio = {
      state: 'running', sampleRate: 8000, destination: {},
      audioWorklet: { addModule: () => new Promise(resolve => completions.push(resolve)) },
      createBuffer: () => ({}),
      createBufferSource: () => ({ connect() {}, start() {} }),
      createGain: () => ({ gain: {}, connect() {}, disconnect() {} })
    };
    switching.setMod(mod);
    const oldStart = switching.play();
    while (completions.length < 1) await Promise.resolve();
    await switching.load('next.mod');
    const newStart = switching.play();
    while (completions.length < 2) await Promise.resolve();
    const currentSetup = switching.setupPromise;
    if (oldFirst) {
      completions[0]();
      assert.equal(await oldStart, false);
      assert.equal(switching.setupPromise, currentSetup, 'Alter Aufbau darf das neue Setup-Promise nicht loeschen');
      assert.equal(nodes.length, 0, 'Veralteter Aufbau darf keinen Node verbinden');
      completions[1]();
      assert.equal(await newStart, true);
    } else {
      completions[1]();
      assert.equal(await newStart, true);
      const activeNode = switching.worklet;
      completions[0]();
      assert.equal(await oldStart, false);
      assert.equal(switching.worklet, activeNode, 'Alter Aufbau darf den aktiven Node nicht ersetzen');
    }
    assert.equal(nodes.length, 1);
    switching.stop();
    assert.equal(nodes[0].messages.at(-1).type, 'stop', 'Stop muss den gestarteten Node erreichen');
    switching.unload();
    assert.equal(nodes[0].connected, false);
  } finally {
    globalThis.fetch = previousFetch;
    globalThis.window = previousWindow;
    globalThis.AudioWorkletNode = previousNode;
  }
}
console.log('Audio-Graph: ueberlappender URL-Wechsel in beiden Abschlussreihenfolgen bestanden.');
