// The suite editor's text form of a scenario suite: one line per scenario,
// `# Group` lines between groups, and the options ActiveAgent's
// ScenarioParser reads back. ActionAgent::Exploration.suite_editor_line
// writes the same line; both are checked against
// test/fixtures/suite-editor-lines.json.

const LIST_EXPECTATIONS = ['tools', 'not_tools', 'contains', 'not_contains'];

// `tool_arguments` as the line holds it: JSON on one line, with each `|`
// written as its escape so the line still splits into its options.
function toolArgumentsText(toolArguments) {
  return JSON.stringify(toolArguments).replace(/\|/g, '\\u007c');
}

// The line Save writes for one scenario:
// `prompt | tools: a, b | not_tools: c | contains: x | not_contains: y |
// tool_arguments: {…} | notes: n | key: k`, leaving out the options the
// scenario has no value for, except its key.
export function scenarioLine(scenario) {
  const expectations = scenario.expectations || {};
  const options = [];
  LIST_EXPECTATIONS.forEach((field) => {
    if (expectations[field]?.length) options.push(`${field}: ${expectations[field].join(', ')}`);
  });
  const toolArguments = expectations.tool_arguments;
  if (toolArguments && Object.keys(toolArguments).length) options.push(`tool_arguments: ${toolArgumentsText(toolArguments)}`);
  if (scenario.notes) options.push(`notes: ${scenario.notes}`);
  options.push(`key: ${scenario.key}`);
  return `${scenario.prompt} | ${options.join(' | ')}`;
}

// The suite as the editor shows it, a `# Group` line before each run of
// scenarios in one group.
export function scenariosToText(scenarios) {
  const lines = [];
  let group = null;
  scenarios.forEach((scenario) => {
    if ((scenario.group || '') !== (group || '')) {
      group = scenario.group;
      if (group) lines.push(`# ${group}`);
    }
    lines.push(scenarioLine(scenario));
  });
  return lines.join('\n');
}
