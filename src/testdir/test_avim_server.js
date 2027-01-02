// Used by test_avim_server.vim: the page has to read the menus of the agents.
//
//   node test_avim_server.js {app.js} {result file}
//
// The screens are those of Claude Code and Copilot at the width of a phone.

'use strict';
const {readMenu, readMode} = require(require('path').resolve(process.argv[2]));
const R = '─'.repeat(50);
const T = {
  model: `❯ /model
${R}
  Select model
  Your pick is the default for new sessions. For
  other models, use --model.

    1.  Default (recommended)  Opus 5.6
    2.  Opus 5.6               For complex work
                               and everyday tasks
    3.  Sonnet 5.6             Most efficient for
                               simpler tasks
    4.  Fable 5.2              For your toughest
                               challenges
  ❯ 5.  Haiku 5.5 ✔            Fastest for quick
                               answers
    ▸   More models


  ◐ Medium effort (default) ←/→ to adjust

  s to use this session only · enter to save ·
  esc to cancel
`,
  open: `${R}
  Select model

    1.  Default (recommended)  Opus 5.6
    2.  Haiku 5.5 ✔            Fastest
  ❯ ▾   More models
    3.  Opus 5.5               Older
    4.  Sonnet 5               Older

  s to use this session only · enter to save ·
  esc to cancel
`,
  part: `${R}
  Select model

  ↑ 4.  Fable 5.2
  ❯ 5.  Haiku 5.5 ✔
  ↓ 6.  Opus 5.5

  enter to select · esc to cancel
`,
  effort: `❯ /effort
${R}
  Effort

     Faster                                Smarter
     ──────────▲──────────────────────────────────
     low    medium     high     xhigh      max
         The default effort for this model


  ←/→ to adjust · s to use this session only ·
  enter to save · esc to cancel
`,
  compact: `❯ /autocompact
${R}
  Auto-compact window
  Current setting for Haiku 5.5: auto (400k
  tokens)

  Auto-compact runs as the context nears this
  size.

  Window:   auto (400k tokens) ›

  ←/→ to adjust · enter to apply · esc to cancel
`,
  trust: `╭${R}╮
│ Confirm folder trust                             │
│ ${'─'.repeat(48)} │
│                                                  │
│ Do you trust the files in this folder?           │
│                                                  │
│ ❯ 1. Yes                                         │
│   2. Yes, and remember this folder for future    │
│   sessions                                       │
│   3. No (Esc)                                    │
│                                                  │
│ ↑/↓ to navigate · enter to select · esc to       │
│ cancel                                           │
╰${R}╯`,
  agents: `● Context Usage
${R}

 Custom Agents

 ❯ 1. Default ✓
   2. pirate · project


 ↑/↓ navigate · enter select · / search · n new
 agent · ? learn more · esc cancel

${R}`,
  models: `${R}
 Select Model

   gpt-6.3-astra
   gpt-6-sol
 ❯ claude-sonnet-5.5
   claude-haiku-5.5
   kimi-k3

 ❯ Search models…

 ↑/↓ to navigate · ←/→ routing profile · shift+tab
 group: recommended · enter to
 select · esc to cancel`,
  plain: `● Steps:
  1. Do this
  2. Then that

✻ Cogitated for 3s
${R}
❯ 
${R}
  auto mode on (shift+tab to cycle)`,
  busy: `● Working
✻ Thinking… (esc to interrupt)
${R}
❯ 
${R}
  esc to interrupt`,
};

const bad = [];
function check(name, title, on, labels, more) {
  const m = readMenu(T[name].split('\n'));
  const got = m && JSON.stringify([m.title, m.on, m.items.map((i) => i.label)]);
  const want = JSON.stringify([title, on, labels]);
  if (got !== want) bad.push(`${name}: expected ${want} but got ${got}`);
  else if (more && !more(m)) bad.push(`${name}: ${JSON.stringify(m)}`);
}
check('model', 'Select model', 4, ['Default (recommended)', 'Opus 5.6', 'Sonnet 5.6', 'Fable 5.2', 'Haiku 5.5', 'More models'],
  (m) => m.once && m.items[4].now && m.items[1].desc === 'For complex work and everyday tasks' && m.step.value === 'Medium effort (default)');
const folds = (m) => m.items.filter((i) => i.fold).map((i) => i.label).join();
check('model', 'Select model', 4, ['Default (recommended)', 'Opus 5.6', 'Sonnet 5.6', 'Fable 5.2', 'Haiku 5.5', 'More models'],
  (m) => folds(m) === 'More models');
check('open', 'Select model', 2, ['Default (recommended)', 'Haiku 5.5', 'More models', 'Opus 5.5', 'Sonnet 5'],
  (m) => folds(m) === 'More models');
check('part', 'Select model', 1, ['Fable 5.2', 'Haiku 5.5', 'Opus 5.5'], (m) => m.above && m.below);
check('effort', 'Effort', 1, ['low', 'medium', 'high', 'xhigh', 'max'], (m) => m.across && m.once);
check('compact', 'Auto-compact window', -1, [], (m) => m.step.name === 'Window' && !m.step.less && m.step.more);
check('trust', 'Confirm folder trust', 0, ['Yes', 'Yes, and remember this folder for future sessions', 'No (Esc)'], (m) => !m.once);
check('agents', 'Custom Agents', 0, ['Default', 'pirate · project']);
check('models', 'Select Model', 2, ['gpt-6.3-astra', 'gpt-6-sol', 'claude-sonnet-5.5', 'claude-haiku-5.5', 'kimi-k3']);
// A list in an answer is not a menu.
for (const name of ['plain', 'busy']) if (readMenu(T[name].split('\n'))) bad.push(`${name}: is not a menu`);
// The mode, from what is below the prompt or in the line above it.
function mode(agent, want, foot, prompt) {
  const rows = ['● I am in plan mode', '  plan', R, prompt || '❯ ', R].concat(foot.split('\n'));
  const got = readMode(rows, 3, agent);
  if (got !== want) bad.push(`mode of ${agent} "${foot}": expected "${want}" but got "${got}"`);
}
mode('claude', 'auto', '  auto mode on (shift+tab to cycle)');
mode('claude', 'auto', '  ⏵⏵ auto mode on (shift+tab to\n  cycle) · esc to interrupt');
mode('claude', 'edits', '  ⏵⏵ accept edits on (shift+tab to cycle)');
mode('claude', 'plan', '  ⏸ plan mode on (shift+tab to cycle)');
mode('claude', 'free', '  ⏵⏵ bypass permissions on (shift+tab to cycle)');
mode('claude', '', '  ? for shortcuts');
mode('claude', '', '  esc to interrupt', '❯ plan');
mode('copilot', 'plan', ' plan · shift+tab switch mode · ctrl+y view/edit plan');
mode('copilot', 'pilot', ' ⚠ autopilot · shift+tab switch mode');
mode('copilot', '', ' shift+tab switch mode                 auto');
mode('gemini', '', ' shift+tab to accept edits');
mode('gemini', 'edits', ' auto-accept edits shift+tab to\n plan');
mode('gemini', 'plan', ' plan shift+tab to manual');
mode('gemini', 'free', ' YOLO ctrl+y');
mode('codex', 'plan', '  gpt-6 high · Plan mode (shift+tab to cycle)');
mode('grok', 'free', '  Grok 4.5 · always-approve');
mode('grok', 'auto', '  Grok 4.5 │ auto');
mode('opencode', 'build', '  Build  Claude Opus');
if (readMode(['╭──── plan ─╮', '│ ❯         │', '╰───────────╯'], 1, 'grok') !== 'plan') bad.push('the mode in the border');

require('fs').writeFileSync(process.argv[3], bad.concat('done').join('\n') + '\n');
