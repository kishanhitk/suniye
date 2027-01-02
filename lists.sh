# The list page of a Mac with no model for answers, over the meetings of seven weeks: the app lists the items of the saved summaries
# itself. Any other question says that it needs a model and stays in the field. Two questions in a row need different texts.
lists() {
  note "=== lists: questions over many meetings with no model"
  quit_app
  note "$(python3 -I library.py library.json "$SUPPORT/meetings" 2>&1 | tail -1)"
  start_app; to_list; sleep 5; shot lists-page
  list lists-week "What did we decide last week?" "from last week:"
  list lists-newest "What did we decide?" "newest meetings"
  list lists-questions "any open questions from last month?" "Open questions in the summar"
  list lists-tasks "What are the action items from last week?" "Open action items from last week"
  list lists-others "What did others promise last week?" "of other people"
  list lists-own "What do I have to do?" "Your open action items"
  list lists-figures "what dates and numbers came up last week?" "Dates and numbers in the summar"
  list lists-model "when is the Whitfield deposition?" "Answers need a model"
  list lists-days "Any decisions from yesterday and today?" "from yesterday and today"
}
list() { # <picture> <question> <text of the answer>
  local before from took; before=$(./ui text "$(app)" | sort)
  note "$(./ui click "$(app)" "Ask your meetings" 5 | tail -1)"; sleep 1
  # Command-A: a question that got no answer stays in the field.
  ./ui key 0 command; ./ui type "$2"; sleep 0.5; ./ui key 36; from=$(date +%s)
  shows "$3" 20 || note "!! \"$2\" does not show \"$3\""
  took=$(($(date +%s) - from)); [ $took -le 4 ] || note "!! \"$2\" is slow: $took s"
  sleep 1; note "\"$2\" took at most $took s: $(comm -13 <(echo "$before") <(./ui text "$(app)" | sort) | tr '\n' '|')"
  shot "$1"
}
