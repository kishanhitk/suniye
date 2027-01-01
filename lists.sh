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
  local before from; before=$(./ui text "$(app)" | sort)
  note "$(./ui click "$(app)" "Ask your meetings" 5 | tail -1)"; sleep 1
  # Command-A: a question that got no answer stays in the field.
  ./ui key 0 command; ./ui type "$2"; sleep 0.5; ./ui key 36; from=$(date +%s)
  shows "$3" 20 || note "!! \"$2\" does not show \"$3\""
  sleep 1; note "\"$2\" took at most $(($(date +%s) - from)) s: $(comm -13 <(echo "$before") <(./ui text "$(app)" | sort) | tr '\n' '|')"
  shot "$1"
}

# When does a user see the answer? Pictures of the screen from the press of Return on, while nothing reads the texts of the app.
# The places of the controls come from one process of the app, and the pictures from a new one.
listspeed() {
  local field meetings
  note "=== listspeed: pictures of the answer"
  quit_app
  note "$(python3 -I library.py library.json "$SUPPORT/meetings" 2>&1 | tail -1)"
  start_app; to_list; sleep 5
  meetings=$(./ui click "$(app)" main-window-section-meetings 5 | sed -nE 's/^clicked .* at ([0-9]+), ([0-9]+)$/\1 \2/p')
  field=$(./ui click "$(app)" "Ask your meetings" 5 | sed -nE 's/^clicked .* at ([0-9]+), ([0-9]+)$/\1 \2/p')
  note "Meetings at $meetings, the field at $field"
  quit_app; start_app; sleep 4
  ./ui clickat $meetings; sleep 3
  pictures 1-others "What did others promise last week?" "$field"
  pictures 2-own "What do I have to do?" "$field"
  pictures 3-tasks "What are the action items from last week?" "$field"
  pictures 4-decide "What did we decide last week?" "$field"
  pictures 5-own-sample "What do I have to do?" "$field" sample
  shot listspeed-end
  # The same question while the test reads the texts of the app, as the other steps do.
  list listspeed-read "What are the action items from last week?" "Open action items from last week"
}
pictures() { # <name> <question> <place of the field> [sample]
  local folder=$OUT/speed-$1 from end p; mkdir -p "$folder"; p=$(app)
  ./ui clickat $3; sleep 1; ./ui key 0 command; ./ui type "$2"; sleep 1
  screencapture -x -t jpg "$folder/before.jpg"
  from=$(now); ./ui key 36
  [ -z "${4:-}" ] || sudo sample "$p" 8 -file "$folder/sample.txt" > /dev/null 2>&1 &
  end=$((from + 14000))
  while [ "$(now)" -lt $end ]; do screencapture -x -t jpg "$folder/$(printf %05d $(($(now) - from))).jpg"; done
  note "$1: $(ls "$folder" | wc -l | tr -d ' ') pictures; $(ps -o time= -p "$p" | tr -d ' ') of the processor"
}
now() { perl -MTime::HiRes=time -e 'printf "%d", time * 1000'; }
