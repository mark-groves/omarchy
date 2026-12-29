#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

run_node_test <<'JS'
const polkit = requireFromRoot('shell/plugins/polkit/PolkitModel.js')
const fs = require('fs')
const vm = require('vm')

assert(polkit.promptLooksFingerprint('Swipe your finger'), 'polkit detects fingerprint prompts')
assert(polkit.promptLooksFingerprint('fprintd verification'), 'polkit detects fprint prompts')
assert(!polkit.promptLooksFingerprint('Password:'), 'polkit ignores password prompts')

assertEqual(
  polkit.authorizationLabel("Authentication is needed to run `/usr/bin/true' as the super user"),
  'Authorize running command',
  'polkit uses a heading for standard pkexec prompts while the command goes on line two'
)
assertEqual(
  polkit.authorizationLabel("Authentication is needed to run `/usr/bin/true' as the super user", undefined, 'Claude'),
  'Authorize Claude to run command',
  'polkit names the agent in the heading for pkexec prompts'
)
assertEqual(
  polkit.authorizationLabel("Authentication is needed to run `/usr/bin/true' as the super user", undefined, ''),
  'Authorize running command',
  'polkit falls back when no agent name is given'
)
assertEqual(
  polkit.authorizationLabel('Authentication is required to format Crucial X10 Pro (/dev/sda)'),
  'Authorize formatting of Crucial X10 Pro (/dev/sda)',
  'polkit says which drive udisks is formatting'
)
assertEqual(
  polkit.authorizationLabel('Authentication is required to change system settings'),
  'Authentication is required to change system settings',
  'polkit preserves custom authorization messages'
)
assertEqual(
  polkit.authorizationLabel('Set up fingerprint authentication', key => key === 'fingerprint.authorize' ? 'Opsæt fingeraftryksgodkendelse' : key),
  'Opsæt fingeraftryksgodkendelse',
  'polkit translates the fingerprint setup policy message through the shell catalog'
)
assertEqual(
  polkit.authorizationLabel('Change how your disk is locked', key => key === 'disklock.authorize' ? 'Skift disklås' : key),
  'Skift disklås',
  'polkit translates the disk lock policy message through the shell catalog'
)
assertEqual(
  polkit.promptProgram('Set up fingerprint authentication'),
  '',
  'fingerprint setup policy message hides the command line'
)
const multilineSh = "Authentication is needed to run `/usr/bin/sh -c\nfor f in /sys/device ... [ -w \"$f\" ] && echo 1 > \"$f\"\ndone\n' as the super user"
assertEqual(
  polkit.authorizationLabel(multilineSh),
  'Authorize running command',
  'polkit keeps a single-line heading for multi-line pkexec commands'
)
assertEqual(
  polkit.authorizationLabel(multilineSh, undefined, 'Antigravity'),
  'Authorize Antigravity to run command',
  'polkit names the agent in the heading for multi-line pkexec commands'
)
assertEqual(
  polkit.authorizationLabel("Authentication is required\nto update\tfirmware\n"),
  'Authentication is required to update firmware',
  'polkit collapses embedded newlines in custom authorization messages'
)
assertEqual(
  polkit.promptProgram(multilineSh),
  "/usr/bin/sh -c\nfor f in /sys/device ... [ -w \"$f\" ] && echo 1 > \"$f\"\ndone\n",
  'promptProgram preserves raw newlines so requester matching stays exact'
)

// A command that knows what its pkexec is for labels the prompt for that
// program once, within its minute; any other prompt keeps its own.
const pacman = "Authentication is needed to run `/usr/bin/pacman' as the super user"
const expected = { program: '/usr/bin/pacman', label: 'Authorize installing ChatGPT Desktop', until: 1000 }
assertEqual(polkit.expectedLabel(pacman, expected, 500), 'Authorize installing ChatGPT Desktop', 'a prompt for the program a command expected says what it asked')
assertEqual(polkit.expectedLabel("Authentication is needed to run `/usr/bin/true' as the super user", expected, 500), '', 'a prompt for another program keeps its own label')
assertEqual(polkit.expectedLabel('Authentication is required to change system settings', expected, 500), '', 'a prompt that names no program keeps its own label')
assertEqual(polkit.expectedLabel(pacman, expected, 1001), '', 'a label not used within its minute is dropped')
assertEqual(polkit.expectedLabel(pacman, null, 500), '', 'with nothing expected a prompt keeps its own label')
const longLine = '/usr/bin/pacman -S --noconfirm valkey redis-cli sidekiq-dashboard postgresql-libs'
const cutPrompt = "Authentication is needed to run `" + longLine.slice(0, 38) + ' ... ' + longLine.slice(-37) + "' as the super user"
assertEqual(polkit.expectedLabel(cutPrompt, { program: longLine, label: 'Claude needs to install Valkey', until: 1000 }, 500), 'Claude needs to install Valkey', 'a long command line expected whole matches the prompt that cuts it')
assertEqual(polkit.expectedLabel("Authentication is needed to run `/usr/bin/pacman -S valkey' as the super user", { program: 'pacman -S valkey', label: 'Install Valkey', until: 1000 }, 500), 'Install Valkey', 'a bare program name matches the resolved path in the prompt')
assertEqual(polkit.expectedLabel("Authentication is needed to run `/usr/bin/unpacman -S valkey' as the super user", { program: 'pacman -S valkey', label: 'Install Valkey', until: 1000 }, 500), '', 'a bare program name does not match a different program suffix')
assertEqual(polkit.expectedLabel("Authentication is needed to run `/usr/bin/echo /usr/bin/pacman -S valkey' as the super user", { program: 'pacman -S valkey', label: 'Install Valkey', until: 1000 }, 500), '', 'a bare program name does not match when appearing inside arguments')
const longExe = '/usr/share/omarchy/bin/omarchy-setup-security-fingerprint-enroll enroll right-index-finger'
const cutExePrompt = "Authentication is needed to run `" + longExe.slice(0, 38) + ' ... ' + longExe.slice(-37) + "' as the super user"
assertEqual(
  polkit.expectedLabel(cutExePrompt, { program: 'omarchy-setup-security-fingerprint-enroll enroll right-index-finger', label: 'Set up fingerprint authentication', until: 1000 }, 500),
  'Set up fingerprint authentication',
  'a bare program name matches even when pkexec cuts inside the executable name'
)
const badPrefixExe = '/usr/share/omarchy/bin/unomarchy-setup-security-fingerprint-enroll enroll right-index-finger'
const cutBadPrefixPrompt = "Authentication is needed to run `" + badPrefixExe.slice(0, 38) + ' ... ' + badPrefixExe.slice(-37) + "' as the super user"
assertEqual(
  polkit.expectedLabel(cutBadPrefixPrompt, { program: 'omarchy-setup-security-fingerprint-enroll enroll right-index-finger', label: 'Set up fingerprint authentication', until: 1000 }, 500),
  '',
  'a bare program name cut inside the executable still rejects a different program prefix'
)
assertEqual(polkit.promptProgram(pacman), '/usr/bin/pacman', 'a pkexec prompt names the program it runs, which a label never hides')
assertEqual(polkit.promptProgram("Authentication is needed to run `/usr/bin/sh -c echo it's' as the super user"), "/usr/bin/sh -c echo it's", 'a command line holding a quote is read up to the quote that closes it')
assertEqual(JSON.stringify(polkit.parseRequester('claude\tClaude\t0\n')), JSON.stringify({ mark: 'claude', name: 'Claude', light: false }), 'parseRequester reads mark, display name, and light flag')
assertEqual(JSON.stringify(polkit.parseRequester('codex\tCodex\t1\n')), JSON.stringify({ mark: 'codex', name: 'Codex', light: true }), 'parseRequester preserves the light-variant flag')
assertEqual(polkit.parseRequester('../../x\tBad\t0'), null, 'a mark is a file name in the agents plugin, never a path')
assertEqual(polkit.parseRequester(''), null, 'empty requester output yields null')

assert(
  polkit.fingerprintConfiguredFromPamConfig(`
# comment
auth sufficient pam_fprintd.so
auth include system-auth
`),
  'polkit detects fingerprint in a PAM config'
)
assert(
  polkit.fingerprintConfiguredFromPamConfig(`
auth [success=1 default=ignore] pam_exec.so quiet /usr/bin/omarchy-hw-laptop-closed
auth sufficient pam_fprintd.so
auth required pam_unix.so
`),
  'polkit detects fingerprint even behind a clamshell gate'
)
assert(
  !polkit.fingerprintConfiguredFromPamConfig(`
account include system-auth
auth include system-auth
auth required pam_unix.so
`),
  'polkit reports no fingerprint when pam_fprintd is absent'
)

// Exercise the production private store with observable lock-state producers.
// A clone id must work too; this boundary cannot depend on the built-in id.
const store = vm.createContext({})
vm.runInContext(fs.readFileSync(path.join(root, 'shell/services/AuthServiceStore.js'), 'utf8'), store)
function lockSource(blocked) {
  const listeners = new Set()
  const signal = { connect(fn) { listeners.add(fn) }, disconnect(fn) { listeners.delete(fn) } }
  return {
    lockRequested: false,
    strandedLock: false,
    strandedLockResolved: !blocked,
    currentlyLocked() { return this.lockRequested },
    lockRequestedChanged: signal,
    lockedChanged: signal,
    strandedLockChanged: signal,
    strandedLockResolvedChanged: signal,
    setBlocked(value) {
      this.strandedLockResolved = true
      this.lockRequested = value
      for (const fn of listeners) fn()
    },
    destroy() {}
  }
}
const agent = { authenticationBlocked: true, destroy() {} }
const lock = lockSource(true)
store.put('custom.polkit', agent)
assert(agent.authenticationBlocked, 'Polkit fails closed before a lock service is available')
store.put('custom.lock', lock)
assert(agent.authenticationBlocked, 'Polkit stays blocked while startup lock discovery is unresolved')
lock.setBlocked(false)
assert(!agent.authenticationBlocked, 'Polkit opens after lock discovery confirms an unlocked session')
lock.setBlocked(true)
assert(agent.authenticationBlocked, 'locking immediately blocks an existing Polkit agent')
const queuedAgent = { authenticationBlocked: true, destroy() {} }
store.put('other.polkit', queuedAgent)
assert(queuedAgent.authenticationBlocked, 'an agent loaded during locking starts blocked')
lock.setBlocked(false)
assert(!agent.authenticationBlocked && !queuedAgent.authenticationBlocked, 'unlock reopens all retained agents')
const otherLock = lockSource(true)
store.put('other.lock', otherLock)
assert(agent.authenticationBlocked, 'any retained locked service keeps authorization blocked')
store.destroy('other.lock')
assert(!agent.authenticationBlocked, 'removing a second lock preserves the remaining unlocked state')
store.destroy('custom.lock')
assert(agent.authenticationBlocked && queuedAgent.authenticationBlocked, 'losing the lock service fails closed')
lock.setBlocked(false)
assert(agent.authenticationBlocked, 'a removed lock cannot reopen authorization through a stale signal')
const replacement = lockSource(true)
store.put('custom.lock', replacement)
store.put('custom.lock', lockSource(false))
replacement.setBlocked(true)
assert(!agent.authenticationBlocked, 'replacing a lock disconnects the old state producer')

// Esc, a finished auth, and a finished drive unlock must not hold the card
// behind a close timer. A polkit result still plays its face exit, which
// already released the keyboard; a drive waiting on that card takes it now.
const gateSource = fs.readFileSync(path.join(root, 'shell/plugins/polkit/AuthenticationGate.qml'), 'utf8')
const agentSource = fs.readFileSync(path.join(root, 'shell/plugins/polkit/PolkitAgent.qml'), 'utf8')
const controllerSource = fs.readFileSync(path.join(root, 'shell/plugins/polkit/PolkitController.qml'), 'utf8')
assert(!/id:\s*closeTimer/.test(controllerSource), 'the password card does not keep a close timer')
assert(!polkit.faceLaneWantsKeyboard({ outcome: 'cancelled', phase: 'closing' }), 'a polkit result releases the keyboard as soon as it has an outcome')
assert(
  /authenticationBlocked:\s*root\.authenticationBlocked/.test(agentSource) &&
    /authenticationGate:\s*authenticationGate/.test(agentSource) &&
    /onRejected:\s*\{[\s\S]*?polkitController\.dismissPolkit\(\)/.test(agentSource),
  'PolkitAgent wires AuthenticationGate into PolkitController and dismisses only Polkit on rejection'
)

const dialogExpr = controllerSource.match(/readonly property bool dialogVisible:\s*([^\n]+)/)[1]
const labelProgramExpr = controllerSource.match(/readonly property string labelProgram:\s*([^\n]+)/)[1]
const extractFn = (name, source = controllerSource) => {
  const m = source.match(new RegExp(`^( *)function ${name}\\([^)]*\\)\\s*\\{([\\s\\S]*?)\\n\\1\\}`, 'm'))
  if (!m) throw new Error('missing function ' + name)
  return m[0]
}
const rejectedHandler = agentSource.match(/onRejected:\s*\{([\s\S]*?)\n    \}/)[1]

const makeScope = () => {
  let cancelled = 0
  let submittedAnswers = []
  const flowObj = {
    message: '',
    inputPrompt: '',
    supplementaryMessage: '',
    isResponseRequired: true,
    responseVisible: false,
    failed: false,
    isCompleted: false,
    isCancelled: false,
    submit: (value) => { submittedAnswers.push(value) },
    cancelAuthenticationRequest: () => {
      cancelled += 1
      flowObj.isCancelled = true
      flowObj.isCompleted = true
    }
  }
  const passwordInput = { text: 'secret' }
  const scope = {
    previewing: false,
    starting: false,
    sessionLocked: false,
    authenticationBlocked: false,
    requestSerial: 1,
    expected: null,
    driveDevice: '',
    driveLabel: '',
    driveQueue: [],
    cancelRevealed: false,
    pointerGate: { reset: () => {} },
    currentLabel: 'label',
    currentMessage: 'auth',
    currentPrompt: '',
    currentSupplementary: '',
    responseRequired: false,
    responseVisible: false,
    failed: false,
    errorFlash: false,
    resolvedUnderLock: false,
    probeLog: [],
    lane: { phase: 'open', epoch: 1, pending: '', outcome: '', prompt: true },
    events: [],
    passwordInput,
    realCard: {
      fieldEmpty: false,
      clearField: () => { passwordInput.text = '' },
      takeAnswer: () => { const v = passwordInput.text; passwordInput.text = ''; return v },
      focusCatcher: () => {}
    },
    polkitAgent: { isActive: true, flow: flowObj },
    trackedFlow: flowObj,
    get flow() { return this.trackedFlow },
    currentAgent: null,
    PolkitModel: polkit,
    I18n: { t: key => key === 'polkit.unlockDrive' ? 'Unlock %1' : key },
    Qt: { callLater: fn => { scope.later.push(fn) } },
    later: [],
    lidWait: { restart: () => {}, stop: () => {} },
    findRequester: () => {},
    refreshLidState: () => {},
    rearmEmptySubmit: () => {},
    noteProbe: () => {},
    lidSettled: () => {},
    refocus: () => {},
    get cancelledCount() { return cancelled },
    get submittedAnswers() { return submittedAnswers }
  }
  scope.root = scope
  scope.polkitController = scope
  scope.dispatch = (event) => {
    scope.events.push(event.type)
    if (event.type === 'open') scope.lane.phase = 'open'
  }
  scope.resetLane = () => {
    scope.lane.phase = 'closed'
    if (scope.realCard) scope.realCard.clearField()
    scope.hideCancel()
  }
  const gate = {
    get blocked() { return scope.authenticationBlocked },
    get flow() { return scope.polkitAgent.flow },
    activeFlow: null,
    polkitController: scope
  }
  vm.createContext(gate)
  vm.runInContext([
    extractFn('pending', gateSource),
    extractFn('rejectBlockedRequest', gateSource),
    `function rejected() { ${rejectedHandler} }`
  ].join('\n'), gate)
  scope.authenticationGate = gate
  vm.createContext(scope)
  vm.runInContext([
    extractFn('authorizationLabel'),
    extractFn('hideCancel'),
    extractFn('syncFromFlow'),
    extractFn('rejectBlockedRequest'),
    extractFn('dismissPolkit'),
    extractFn('beginRealFlow'),
    extractFn('submitResponse'),
    extractFn('nextDrive'),
    extractFn('beginDrive'),
    extractFn('driveChecked'),
    extractFn('cancelRequest'),
    extractFn('noteFlowEnded'),
    extractFn('onAuthenticationSucceeded'),
    extractFn('onAuthenticationRequestCancelled')
  ].join('\n'), scope)
  scope.isDialogVisible = () => vm.runInContext(`(${dialogExpr})`, scope)
  scope.getLabelProgram = () => vm.runInContext(`(${labelProgramExpr})`, scope)
  return scope
}

{
  const s = makeScope()
  assert(s.isDialogVisible(), 'polkit dialog is visible while active and unblocked')
  s.cancelRequest()
  assertEqual(s.events[0], 'cancelled', 'cancelling polkit lets the face lane play its exit')
  assertEqual(s.cancelledCount, 1, 'cancelling polkit forwards cancellation to the flow')
  s.onAuthenticationSucceeded()
  assert(s.events.includes('succeeded'), 'successful polkit auth settles in the same turn')
}
{
  const s = makeScope()
  s.expected = { program: '/usr/bin/pacman', label: 'Install Valkey', until: Date.now() + 60000 }
  s.authenticationBlocked = true
  assert(!s.isDialogVisible(), 'a blocked Polkit dialog is hidden even before LockCover updates')
  s.beginRealFlow(s.polkitAgent.flow)
  assertEqual(s.cancelledCount, 1, 'a blocked flow is cancelled before taking the card')
  assertEqual(s.passwordInput.text, '', 'rejection clears credentials')
  assertEqual(s.expected, null, 'rejection clears any expected label')
  s.authenticationBlocked = false
  assert(!s.isDialogVisible(), 'unlock cannot reveal a rejected request still tearing down')
}
{
  const s = makeScope()
  s.beginDrive('/dev/sdb1', 'Backup')
  s.passwordInput.text = 'drive-pass'
  s.authenticationBlocked = true
  s.beginRealFlow(s.polkitAgent.flow)
  assertEqual(s.cancelledCount, 1, 'a drive prompt cannot admit a blocked Polkit request')
  assertEqual(s.driveDevice, '/dev/sdb1', 'a rejected Polkit request leaves the drive device intact')
  assertEqual(s.currentLabel, 'Unlock Backup', 'a rejected Polkit request leaves the independent drive prompt intact')
  assertEqual(s.passwordInput.text, 'drive-pass', 'a rejected Polkit request does not clear the drive passphrase')
}
{
  const s = makeScope()
  s.authenticationBlocked = true
  s.submitResponse(false)
  assertEqual(s.cancelledCount, 1, 'submitting while blocked cancels the Polkit request')
  assertEqual(s.submittedAnswers.length, 0, 'submitting while blocked never forwards credentials to PAM')
  assertEqual(s.passwordInput.text, '', 'submitting while blocked clears the field')
}
{
  const s = makeScope()
  s.currentLabel = ''
  s.polkitAgent.flow.message = pacman
  s.expected = { program: '/usr/bin/pacman', label: 'Install Valkey', until: Date.now() + 60000 }
  s.beginRealFlow(s.polkitAgent.flow)
  assertEqual(s.currentLabel, 'Install Valkey', 'beginRealFlow applies an expected label for its program')
  assertEqual(s.expected, null, 'consuming an expected label clears it for subsequent requests')
}
{
  const s = makeScope()
  s.onAuthenticationRequestCancelled()
  assertEqual(s.events[0], 'cancelled', 'a remote polkit cancellation settles in the same turn')
}
{
  const s = makeScope()
  s.driveQueue = [{ device: '/dev/sdb1', label: 'Backup' }]
  s.cancelRequest()
  assertEqual(s.driveDevice, '/dev/sdb1', 'a queued drive takes the card in the same turn as cancel')
  assertEqual(s.currentLabel, 'Unlock Backup', 'a queued drive names itself as it takes the card')
  assertEqual(s.cancelledCount, 1, 'handing the card to a drive still cancels the polkit flow')
  s.noteFlowEnded()
  assertEqual(s.driveDevice, '/dev/sdb1', 'polkitd finishing does not clear the drive that took the card')
  assertEqual(s.currentLabel, 'Unlock Backup', 'polkitd finishing keeps the drive label')
  s.driveChecked('/dev/sdb1', 0, '')
  assertEqual(s.driveDevice, '', 'a successful drive unlock clears the card in the same turn')
  assertEqual(s.lane.phase, 'closed', 'a successful drive unlock does not wait out an exit')
}
{
  // Multi-line labels and commands collapse to a single line in the pill,
  // and whitespace-only messages fall back to the default prompt.
  const s = makeScope()
  s.currentLabel = 'Apply\nGPU   workaround'
  s.currentMessage = multilineSh
  assertEqual(s.authorizationLabel(multilineSh), 'Apply GPU workaround', 'agent authorizationLabel flattens multi-line custom labels')
  assertEqual(
    s.getLabelProgram(),
    '/usr/bin/sh -c for f in /sys/device ... [ -w "$f" ] && echo 1 > "$f" done',
    'agent labelProgram flattens multi-line commands for display'
  )
  s.currentLabel = ''
  assertEqual(
    s.getLabelProgram(),
    '/usr/bin/sh -c for f in /sys/device ... [ -w "$f" ] && echo 1 > "$f" done',
    'unlabelled pkexec prompt still shows its command on the second line'
  )
  s.currentMessage = 'Authentication is required to format Crucial X10 Pro (/dev/sda)'
  assertEqual(s.getLabelProgram(), '', 'non-pkexec prompts leave the second line empty')
  s.currentLabel = '   \n  '
  assertEqual(s.authorizationLabel('  \n\t '), 'polkit.authenticationNeeded', 'whitespace-only label and message fall back to default authentication prompt')
}
{
  // Revealing the Cancel pill on one prompt never leaks into the next prompt
  // (whether advancing to a queued drive or preempting a drive with polkit).
  const s = makeScope()
  s.cancelRevealed = true
  s.driveQueue = [{ device: '/dev/sdb1', label: 'Backup' }]
  s.cancelRequest()
  assertEqual(s.cancelRevealed, false, 'cancelling polkit resets cancelRevealed before advancing to a queued drive')
  s.cancelRevealed = true
  s.previewing = false
  s.driveDevice = ''
  s.requestSerial = 1
  s.expected = null
  s.currentMessage = ''
  s.syncFromFlow = () => {}
  s.findRequester = () => {}
  s.refreshLidState = () => {}
  s.lidWait = { restart() {} }
  s.rearmEmptySubmit = () => {}
  s.beginRealFlow({ isCompleted: false })
  assertEqual(s.cancelRevealed, false, 'preempting an active drive prompt with polkit resets cancelRevealed')
}
JS

# requester.py finds the agent a pkexec prompt comes from in OMARCHY_PROC_ROOT:
# this user's pkexec running the prompt's command line, then up its parents.
uid=$(id -u)
proc_dir=$(mktemp -d)
trap 'rm -rf "$proc_dir"' EXIT

fake_process() { # pid ppid comm uid [arguments...]
  local pid=$1 ppid=$2 comm=$3 owner=$4
  shift 4
  mkdir -p "$proc_dir/$pid"
  printf '%s\n' "$comm" >"$proc_dir/$pid/comm"
  printf '%s (%s) S %s 0 0\n' "$pid" "$comm" "$ppid" >"$proc_dir/$pid/stat"
  printf 'Name:\t%s\nUid:\t%s\t0\t0\t0\n' "$comm" "$owner" >"$proc_dir/$pid/status"
  printf '%s\0' "$comm" "$@" >"$proc_dir/$pid/cmdline"
  : >"$proc_dir/$pid/environ"
}

requester() {
  OMARCHY_PROC_ROOT="$proc_dir" python3 "$ROOT/shell/plugins/polkit/requester.py" "$1"
}

long=(/usr/bin/pacman -S --noconfirm valkey redis-cli sidekiq-dashboard postgresql-libs)
fake_process 100 1 claude "$uid"
fake_process 101 100 bash "$uid"
fake_process 102 101 pkexec "$uid" --disable-internal-agent "${long[@]}"
shown="${long[*]}"
shown="${shown:0:38} ... ${shown: -37}"
[[ $(requester "$shown") == $'claude\tClaude\t0' ]] || fail "polkit names the agent a pkexec runs under, its command line cut as the prompt cuts it"
pass "polkit names the agent a pkexec runs under, its command line cut as the prompt cuts it"

rm -rf "${proc_dir:?}"/*
fake_process 100 1 foot "$uid"
fake_process 101 100 bash "$uid"
fake_process 102 101 pkexec "$uid" /usr/bin/true
[[ -z $(requester /usr/bin/true) ]] || fail "polkit names no agent for a pkexec from a terminal"
pass "polkit names no agent for a pkexec from a terminal"

rm -rf "${proc_dir:?}"/*
fake_process 100 1 claude "$uid"
fake_process 101 100 pkexec "$uid" /usr/bin/pacman -Syu
[[ -z $(requester "/usr/bin/rm -rf /srv") ]] || fail "polkit names no agent when no pkexec runs the prompt's command line"
pass "polkit names no agent when no pkexec runs the prompt's command line"

rm -rf "${proc_dir:?}"/*
fake_process 100 1 node "$uid"
fake_process 101 100 bash "$uid"
printf 'PATH=/usr/bin\0CLAUDECODE=1\0' >"$proc_dir/101/environ"
fake_process 102 101 pkexec "$uid" true
[[ $(requester /usr/local/bin/true) == $'claude\tClaude\t0' ]] || fail "polkit knows Claude Code by its environment, and a program given by name by the end of the line"
pass "polkit knows Claude Code by its environment, and a program given by name by the end of the line"
[[ -z $(requester "/usr/bin/echo /usr/local/bin/true") ]] || fail "polkit does not match a bare program name when it appears in arguments"
pass "polkit does not match a bare program name when it appears in arguments"

rm -rf "${proc_dir:?}"/*
fake_process 100 1 node "$uid" /usr/bin/copilot --stdio
fake_process 101 100 pkexec "$uid" -- /usr/bin/true
[[ $(requester /usr/bin/true) == $'copilot\tCopilot\t1' ]] || fail "polkit recognizes interpreter-wrapped agents and pkexec -- separator"
pass "polkit recognizes interpreter-wrapped agents and pkexec -- separator"

rm -rf "${proc_dir:?}"/*
fake_process 100 1 bash "$uid"
printf 'ANTIGRAVITY_AGENT=1\0' >"$proc_dir/100/environ"
fake_process 101 100 pkexec "$uid" /usr/bin/true
[[ $(requester /usr/bin/true) == $'agy\tAntigravity\t1' ]] || fail "polkit recognizes Antigravity from its environment"
pass "polkit recognizes Antigravity from its environment"

rm -rf "${proc_dir:?}"/*
fake_process 100 1 claude "$uid"
fake_process 101 100 pkexec "$uid" /usr/bin/true
fake_process 200 1 codex "$uid"
fake_process 201 200 pkexec "$uid" /usr/bin/pacman -Syu
fake_process 300 1 grok 4242
fake_process 301 300 pkexec 4242 /usr/bin/pacman -Syu
[[ $(requester "/usr/bin/pacman -Syu") == $'codex\tCodex\t1' ]] || fail "polkit picks the pkexec that runs the prompt's command line, of this user"
pass "polkit picks the pkexec that runs the prompt's command line, of this user"

rm -rf "${proc_dir:?}"/*
fake_process 100 1 claude "$uid"
fake_process 101 100 pkexec "$uid" /usr/bin/true
fake_process 200 1 foot "$uid"
fake_process 201 200 pkexec "$uid" /usr/bin/true
[[ -z $(requester /usr/bin/true) ]] || fail "polkit names no agent when two waiting pkexecs disagree"
pass "polkit names no agent when two waiting pkexecs disagree"

rm -rf "${proc_dir:?}"/*
multiline_script=$'for f in /sys/devices/system/cpu/cpu*/cpufreq/boost; do\n  [ -w "$f" ] && echo 1 > "$f"\ndone'
fake_process 100 1 agy "$uid"
fake_process 101 100 pkexec "$uid" /usr/bin/sh -c "$multiline_script"
multiline_raw="/usr/bin/sh -c $multiline_script"
multiline_shown="${multiline_raw:0:38} ... ${multiline_raw: -37}"
[[ $(requester "$multiline_shown") == $'agy\tAntigravity\t1' ]] || fail "polkit still recognizes the agent behind a multi-line pkexec command"
pass "polkit still recognizes the agent behind a multi-line pkexec command"

require_quickshell "Polkit cancellation lifecycle"
(
  run_qml_fixture polkit-authentication-gate "Polkit gate cancels active and newly arriving locked requests"
)
