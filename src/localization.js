// Die Einzeldatei folgt der bevorzugten Browsersprache.
function webMessages(languages) {
  const language = languages.find(tag => /^(de|en)(-|$)/i.test(tag))?.slice(0, 2).toLowerCase() || 'en';
  const german = language === 'de';
  return {
    language,
    active: german ? '▶ AKTIV' : '▶ ACTIVE',
    audioError: german ? 'Audio konnte nicht vorbereitet werden' : 'Could not prepare audio',
    audioPosition: german ? 'Titelposition' : 'Track position',
    autoplay: german ? 'AUTOMATISCH WEITERSPIELEN' : 'AUTO-PLAY',
    channel1: german ? 'K1' : 'CH1',
    channel2: german ? 'K2' : 'CH2',
    channel3: german ? 'K3' : 'CH3',
    channel4: german ? 'K4' : 'CH4',
    dark: german ? 'DUNKEL' : 'DARK',
    dragHint: german ? 'oder hierher ziehen' : 'or drag and drop',
    drop: german ? 'MOD-DATEI ODER ORDNER HIER ABLEGEN' : 'DROP MOD FILE OR FOLDER HERE',
    emptyDrop: german ? 'Keine .mod-Dateien in der Auswahl gefunden.' : 'No .mod files found in the drop.',
    emptyFolder: german ? 'Keine .mod-Dateien im Ordner gefunden.' : 'No .mod files found in the folder.',
    emptyHint: german
      ? 'MOD-Datei oder Ordner öffnen oder hierher ziehen. Unterstützt ProTracker-Module mit vier Kanälen (M.K., FLT4, 4CHN, …).'
      : 'Open a MOD file or folder, or drag it here. Supports 4-channel ProTracker modules (M.K., FLT4, 4CHN, …).',
    emptyTitle: german ? '♦ AMIGA PROTRACKER MOD-SPIELER ♦' : '♦ AMIGA PROTRACKER MOD PLAYER ♦',
    emptySong: name => german ? `Leeres MOD (Songlänge 0): ${name}` : `Empty MOD (song length 0): ${name}`,
    file: german ? 'DATEI…' : 'FILE…',
    fileLabel: german ? 'DATEI:' : 'FILE:',
    folder: german ? 'ORDNER…' : 'FOLDER…',
    footerEngine: german ? '♦ AMIGA PROTRACKER WIEDERGABE ♦' : '♦ AMIGA PROTRACKER RENDERER ♦',
    idle: german ? '■ INAKTIV' : '■ IDLE',
    instruments: german ? 'INSTRUMENTE' : 'INSTRUMENTS',
    invalidSignature: (signature, name) => german
      ? `Ungültige MOD-Signatur „${signature}“: ${name}`
      : `Invalid MOD signature “${signature}”: ${name}`,
    light: german ? 'HELL' : 'LIGHT',
    load: german ? 'LADEN:' : 'LOAD:',
    loadError: german ? 'Fehler beim Laden' : 'Could not load file',
    modules: german ? 'Module' : 'Modules',
    modCount: count => `— ${count} MOD${count === 1 ? '' : 's'} —`,
    noFile: german ? 'KEINE DATEI GELADEN' : 'NO FILE LOADED',
    noSequence: german ? 'KEINE SEQUENZDATEN' : 'NO SEQUENCE DATA',
    play: german ? 'ABSPIELEN' : 'PLAY',
    playbackError: german ? 'Wiedergabe fehlgeschlagen' : 'Playback failed',
    playing: german ? 'LÄUFT' : 'PLAYING',
    row: german ? 'ZEILE' : 'ROW',
    rowLabel: german ? 'ZEILE:' : 'ROW:',
    speed: german ? 'TEMPO:' : 'SPEED:',
    status: 'STATUS:',
    stop: german ? 'STOPP' : 'STOP',
    stopped: german ? 'GESTOPPT' : 'STOPPED',
    tooShort: (bytes, name) => german ? `MOD zu klein (${bytes} Bytes): ${name}` : `MOD too short (${bytes} bytes): ${name}`,
    trackPosition: german ? 'TITELPOSITION:' : 'TRACK POSITION:',
    unnamed: german ? '(unbenannt)' : '(untitled)',
    version: 'VERSION',
    volume: german ? 'LAUTST.:' : 'VOL:',
    volumeLabel: german ? 'Lautstärke' : 'Volume'
  };
}
