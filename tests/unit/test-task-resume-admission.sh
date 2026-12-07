#!/usr/bin/env bash
# Execute task-resume selection with inert native task tools.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Task resume dependency admission"
test_case "resume starts only a currently unblocked pending task"
if python3 - "$PROJECT_ROOT" <<'PY'
import json
from pathlib import Path
import re
import subprocess
import sys
import unittest

root = Path(sys.argv[1])
entries = [root / '.claude/skills/skill-task-management-v2/SKILL.md',
           root / 'skills/skill-task-management/SKILL.md']
codex = root / 'codex-skills/skill-task-management/SKILL.md'
if codex.exists():
    entries.append(codex)


class ResumeAdmission(unittest.TestCase):
    def test_selection(self):
        cases = [
            ('blocked first', [{'id': 'blocked', 'status': 'pending', 'blockedBy': ['dep']},
                               {'id': 'ready', 'status': 'pending', 'blockedBy': []}], 'ready', None),
            ('all blocked', [{'id': 'blocked', 'status': 'pending', 'blockedBy': ['dep']}], None, 'blocked'),
            ('no pending', [], None, 'pending'),
            ('other statuses', [{'id': 'done', 'status': 'completed'},
                                {'id': 'active', 'status': 'in_progress'},
                                {'id': 'ready', 'status': 'pending'}], 'ready', None),
            ('missing dependency field', [{'id': 'ready', 'status': 'pending'}], 'ready', None),
        ]
        for entry in entries:
            text = entry.read_text().split('#### Step 4: Execute Based on Choice', 1)[1]
            recipe = re.search(r'```javascript\n(.*?)\n\s*```', text, re.S)[1]
            for label, tasks, expected, message in cases:
                with self.subTest(entry=str(entry), scenario=label):
                    self.check(recipe, tasks, tasks, expected, message)
            with self.subTest(entry=str(entry), scenario='changed while choosing'):
                self.check(recipe, [{'id': 'formerly-ready', 'status': 'pending'}],
                           [{'id': 'formerly-ready', 'status': 'pending', 'blockedBy': ['dep']}],
                           None, 'blocked')

    def test_proceed_refreshes_after_completing_the_current_task(self):
        before = [
            {'id': 'current', 'status': 'in_progress'},
            {'id': 'dependent', 'status': 'pending', 'blockedBy': ['current']},
            {'id': 'later', 'status': 'pending', 'blockedBy': []},
        ]
        cases = [
            ('newly unblocked', [{'id': 'dependent', 'status': 'pending', 'blockedBy': []},
                                 before[2]], None, 'dependent', None),
            ('still blocked', [
                {'id': 'dependent', 'status': 'pending', 'blockedBy': ['other', 'review']},
                {'id': 'followup', 'status': 'pending', 'blockedBy': ['dependent']},
            ], None, None, 'blocked'),
            ('empty', [], None, None, 'pending'),
            ('completion refused', before, 'completed', None, 'could not complete'),
            ('start refused', [before[2]], 'in_progress', 'later', 'could not start'),
            ('completion not recorded', before, 'unrecorded:completed', None, 'could not confirm completion'),
            ('start not recorded', [before[2]], 'unrecorded:in_progress', 'later', 'could not confirm start'),
            ('another task is already active', [
                {'id': 'existing', 'status': 'in_progress'}, before[2],
            ], None, None, 'task existing is still in progress'),
            ('start readback has a new blocker', [before[2]], 'new-blocker', 'later',
             'could not confirm start'),
            ('retry after missing start readback', [before[2]], 'lost-readback', 'later',
             'completion has not been confirmed'),
        ]
        for entry in entries:
            section = entry.read_text().split('### 4. Proceeding to Next Steps', 1)[1]
            recipes = re.findall(r'```javascript\n(.*?)\n```', section.split('#### Step 3:', 1)[0], re.S)
            self.assertEqual(len(recipes), 2)
            for label, after, refused, expected, message in cases:
                with self.subTest(entry=str(entry), scenario=label):
                    harness = f'const before = {json.dumps(before)}, after = {json.dumps(after)};\n'
                    harness += f'const refused = {json.dumps(refused)};\n'
                    harness += '''const updates = [], messages = [];
let state = before;
let loseReadback = false;
const TaskList = () => {
  if (loseReadback) {
    loseReadback = false;
    throw new Error('Task list unavailable');
  }
  return state;
};
const TaskUpdate = change => {
  updates.push(change);
  if (change.status === refused) return { success: false };
  if (`unrecorded:${change.status}` === refused) return { success: true };
  if (change.status === 'completed') {
    state = [{ ...before[0], status: 'completed' }, ...after];
  } else {
    state = state.map(task => task.id === change.taskId ? { ...task, status: change.status } : task);
    if (refused === 'new-blocker') {
      state = state.map(task => task.id === change.taskId ? { ...task, blockedBy: ['review'] } : task);
    }
    loseReadback = refused === 'lost-readback';
  }
  return { success: true };
};
const console = {log: text => messages.push(text)};
'''
                    harness += 'function proceed(confirmedCompletedTaskId) {\ntry {\n'
                    harness += '\n'.join(recipes) + '\n} catch (error) { messages.push(error.message); }\n}\n'
                    harness += "proceed('current');\nif (refused === 'lost-readback') proceed('');\n"
                    harness += '\nprocess.stdout.write(JSON.stringify({updates, messages}));\n'
                    result = subprocess.run(['node', '-e', harness], capture_output=True, text=True, timeout=10)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    data = json.loads(result.stdout)
                    updates = [{'taskId': 'current', 'status': 'completed'}]
                    if expected:
                        updates.append({'taskId': expected, 'status': 'in_progress'})
                    self.assertEqual(data['updates'], updates)
                    if message:
                        self.assertIn(message, ' '.join(data['messages']).lower())
                    self.assertEqual(any('Proceeding with:' in msg for msg in data['messages']),
                                     expected is not None and refused is None)
                    self.assertEqual(any(msg.startswith('✓ ') for msg in data['messages']),
                                     refused not in ('completed', 'unrecorded:completed'))
                    if label == 'still blocked':
                        self.assertIn('Task dependent is blocked by other, review.', data['messages'])
                        self.assertIn('Task followup is blocked by dependent.', data['messages'])

    def check(self, recipe, old_tasks, current_tasks, expected, message):
        harness = 'const pending = ' + json.dumps(old_tasks) + '.filter(t => t.status === "pending");\n'
        harness += 'const TaskList = () => ' + json.dumps(current_tasks) + ';\n'
        harness += '''const updates = [], messages = [];
const TaskUpdate = change => updates.push(change);
const console = {log: text => messages.push(text)};
'''
        harness += recipe
        harness += '\nprocess.stdout.write(JSON.stringify({updates, messages}));\n'
        result = subprocess.run(['node', '-e', harness], capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(data['updates'], [] if expected is None else
                         [{'taskId': expected, 'status': 'in_progress'}])
        if message:
            self.assertIn(message, ' '.join(data['messages']).lower())


unittest.main(argv=[sys.argv[0]], verbosity=2)
PY
then test_pass; else test_fail "resume ignored dependencies, stale state, or an empty queue"; fi
test_summary
