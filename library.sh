# Questions over the meetings of seven weeks, with the model that the step "model" downloads. No other step has more than a few meetings.
library() {
  local end=$(($(date +%s) + 240))
  note "=== library: questions over many meetings"
  # An Ask stops a summary at work, and its time would hold the stop.
  while grep -qE '"status" *: *"summarizing"' "$SUPPORT"/meetings/*/meeting.json && [ "$(date +%s)" -lt $end ]; do sleep 3; done
  quit_app
  note "$(python3 -I library.py library.json "$SUPPORT/meetings" 2>&1 | tail -1)"
  start_app; to_list; sleep 5; shot library-list
  # A person who is in no calendar event, two subjects of two meetings, a task of a long call, a question in another language than the call,
  # a question about no subject, a subject that no meeting has, and two facts that a later meeting changed.
  ask library-person "Ask your meetings" "What did Vivek say was wrong with the water?"
  ask library-two "Ask your meetings" "what's the monthly budget for the QA contractor and what price per technician did we agree with Coolair"
  ask library-task "Ask your meetings" "what does Marta have to send to legal and by when?"
  ask library-hinglish "Ask your meetings" "shaadi mein kitne mehmaan aa rahe hain"
  ask library-general "Ask your meetings" "What should I focus on today?"
  ask library-absent "Ask your meetings" "What did we say about the office move?"
  ask library-changed-date "Ask your meetings" "when is the Whitfield deposition?"
  ask library-changed-person "Ask your meetings" "who's training the ward on the new pumps?"
}
