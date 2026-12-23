# The download of the local model when its server does not answer: the page names the cause, and a second try works.
server() { # gone | back
  case $1 in
    gone) printf '127.0.0.1 huggingface.co\n::1 huggingface.co\n' | sudo tee -a /etc/hosts > /dev/null ;;
    back) sudo sed -i '' '/ huggingface\.co$/d' /etc/hosts ;;
  esac
  sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder
}
downloads() { ./ui text "$(app)" | grep -iE 'download|Cancel' | tr '\n' '|'; }

offline() {
  note "=== offline: the model download with no server"
  mkdir -p "$OUT/offline"
  ./ui press "$(app)" Summary 3; sleep 1
  note "before: $(downloads)"
  server gone
  ./ui press "$(app)" "Download*" 5 || note "!! no Download button"
  sleep 8; note "no server: $(downloads)"; shot offline-failed
  case $(downloads) in *"Download failed"*) ;; *) note "!! the page does not say that the download failed" ;; esac
  server back
  ./ui press "$(app)" "Download*" 5 || note "!! no Download button after the failure"
  sleep 5; note "the second try: $(downloads)"; shot offline-again
  ./ui press "$(app)" Cancel 5 || note "!! no Cancel button"
  sleep 3; note "after Cancel: $(downloads)"; shot offline-canceled
  case $(downloads) in *"Download failed"* | *anceled*) note "!! the page calls the cancel a failure" ;; esac
}
