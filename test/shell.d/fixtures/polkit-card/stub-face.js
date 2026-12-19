.pragma library
// A face chrome volume module with real timings.
var volumeVersion = 1
function holdMs(state) { return state === "scanning" ? 0 : 250 }
function scanMs() { return 200 }
