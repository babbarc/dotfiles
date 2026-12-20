#!/usr/bin/env bash
# tests/irssi-config.test.sh - behavior tests for the managed irssi setup.
#
# Intent (from the user's asks "get my irssi working correctly ... a good
# theme ... easy to use and elegant and professional looking" and the
# DesiTorrents IRC instructions "ensure we are connected to dt via irssi"):
# validate the generated ~/.irssi tree on a scratch chezmoi destination, never
# the real home.
#
# Coverage:
# - dot_irssi/modify_private_config generates a mode-600 config with five
#   TLS-verified networks (DesiTorrents on port 7000 per its channel
#   instructions), both private trackers auto-connecting, both
#   tracked channels autojoining, no stale proxy/CTCP/autodl/window-geometry
#   settings, and preserves the existing NickServ and DesiTorrents Insaaf
#   autosendcmd lines (or falls back to pass entries);
# - no literal NickServ or Insaaf secret is committed anywhere in the repository;
# - dot_irssi/rose-pine-moon.theme defines every abstract in irssi's shipped
#   default theme;
# - irssi starts headless against the generated home with --noconnect, loads
#   the theme and the five curated scripts without errors or unknown formats.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# dotfiles_test_tmproot's trap is installed inside the command-substitution
# subshell that produces each path, so this file owns cleanup of its own
# recreated scratch directories and disposable tmux server.
IRSSI_TEST_DIRS=()
IRSSI_TMUX_SESSION=
irssi_test_cleanup() {
  if [ -n "$IRSSI_TMUX_SESSION" ]; then
    tmux -L "$IRSSI_TMUX_SESSION" kill-server >/dev/null 2>&1 || true
  fi
  local d
  for d in "${IRSSI_TEST_DIRS[@]:-}"; do
    [ -n "$d" ] && rm -rf "$d"
  done
}
trap irssi_test_cleanup EXIT

# Pseudo-secret fixture values: these prove preservation without ever
# containing a real credential and are only used inside the test.
FAKE_MAM_AUTOSEND='autosendcmd = "/msg NickServ identify FAKE-MAM-TOKEN";'
FAKE_OT_AUTOSEND='autosendcmd = "/msg NickServ IDENTIFY FAKE-OT-TOKEN";'
FAKE_DT_AUTOSEND='autosendcmd = "/msg Insaaf enter #chat-dt FAKE-DT-USER FAKE-DT-KEY";'
FAKE_PASS_TOKEN='FAKE-PASS-TOKEN'

irssi_fixture_seed_config() {
  local dest=$1
  mkdir -p "$dest/.irssi"
  cat > "$dest/.irssi/config" <<EOF
servers = ( { address = "irc.dal.net"; chatnet = "DALnet"; port = "6667"; }, );
chatnets = {
  Myanonamouse = {
    type = "IRC";
    $FAKE_MAM_AUTOSEND
    usermode = "+cirx";
  };
  opentrackers = {
    type = "IRC";
    $FAKE_OT_AUTOSEND
  };
  DesiTorrents = {
    type = "IRC";
    $FAKE_DT_AUTOSEND
  };
};
EOF
  chmod 640 "$dest/.irssi/config"
  # Stale tmux-only nicklist copies from the hand-maintained tree: the
  # declarative remove_ entries must delete both on apply.
  mkdir -p "$dest/.irssi/scripts/autorun"
  : > "$dest/.irssi/scripts/autorun/tmux-nicklist-portable.pl"
  : > "$dest/.irssi/scripts/tmux-nicklist-portable.pl"
}

irssi_scratch_apply() {
  local tag=$1 scratch_home scratch_dest scratch_cache
  scratch_home=$(dotfiles_test_tmproot "irssi-${tag}-home")
  scratch_dest=$(dotfiles_test_tmproot "irssi-${tag}-dest")
  scratch_cache=$(dotfiles_test_tmproot "irssi-${tag}-cache")
  IRSSI_TEST_DIRS+=("$scratch_home" "$scratch_dest" "$scratch_cache")
  mkdir -p "$scratch_home/.config/dotfiles" "$scratch_dest/.irssi" "$scratch_cache"
  cp "$ROOT/env.example" "$scratch_home/.config/dotfiles/env"
  irssi_fixture_seed_config "$scratch_dest"
  HOME="$scratch_home" chezmoi init --source "$ROOT" --destination "$scratch_dest" --cache "$scratch_cache" --no-tty \
    >/dev/null 2>&1 || fail "chezmoi init failed for irssi ${tag} fixture"
  HOME="$scratch_home" chezmoi apply --source "$ROOT" --destination "$scratch_dest" --cache "$scratch_cache" --no-tty \
    >/dev/null 2>&1 || fail "chezmoi apply failed for irssi ${tag} fixture"
  # The helper's trap lives in the command-substitution subshell, so pass
  # the paths back through a global instead of stdout.
  IRSSI_SCRATCH_HOME=$scratch_home
  IRSSI_SCRATCH_DEST=$scratch_dest
  IRSSI_SCRATCH_CACHE=$scratch_cache
}

test_irssi_modify_config_generates_clean_tls_setup() {
  local dest config second_out mode
  command -v chezmoi >/dev/null 2>&1 || { echo "skip: chezmoi not found for irssi config test"; return 0; }

  irssi_scratch_apply config
  dest=$IRSSI_SCRATCH_DEST
  config="$dest/.irssi/config"
  [ -f "$config" ] || fail "chezmoi apply did not create ~/.irssi/config"

  mode=$(stat -c '%a' "$config")
  [ "$mode" = "600" ] || fail "generated ~/.irssi/config mode is $mode, expected 600"

  # Existing autosendcmd lines survive; no other old chatnet does.
  assert_contains "$(cat "$config")" "$FAKE_MAM_AUTOSEND" "modify_config dropped the Myanonamouse autosendcmd line"
  assert_contains "$(cat "$config")" "$FAKE_OT_AUTOSEND" "modify_config dropped the opentrackers autosendcmd line"
  assert_contains "$(cat "$config")" "$FAKE_DT_AUTOSEND" "modify_config dropped the DesiTorrents Insaaf autosendcmd line"
  assert_not_contains "$(cat "$config")" "DALnet" "stale DALnet chatnet/server survived"

  # The DesiTorrents Insaaf command sits inside the DesiTorrents chatnet block.
  assert_contains "$(awk '/^  DesiTorrents = \{/{inb=1} inb {print} inb && /^  \};/{exit}' "$config")" \
    "$FAKE_DT_AUTOSEND" "Insaaf autosendcmd is not inside the DesiTorrents chatnet"

  # Exactly five TLS-verified servers, all with certificate verification.
  [ "$(grep -c 'address = "' "$config")" = "5" ] || fail "expected 5 server entries, found $(grep -c 'address = "' "$config")"
  for addr in irc.myanonamouse.net irc.opentrackers.org irc.desitorrents.tv irc.libera.chat irc.oftc.net; do
    assert_contains "$(cat "$config")" "address = \"$addr\";" "missing server $addr"
  done
  [ "$(grep -c 'use_tls = "yes"' "$config")" = "5" ] || fail "not every server uses TLS"
  [ "$(grep -c 'tls_verify = "yes"' "$config")" = "5" ] || fail "not every server verifies TLS certificates"

  # Both private trackers auto-connect; both tracked channels autojoin.
  [ "$(grep -c 'autoconnect = "yes"' "$config")" = "2" ] || fail "expected two autoconnect = yes servers"
  [ "$(awk '/address = "irc.myanonamouse.net"/{inb=1} inb && /autoconnect = "yes"/{print; exit}' "$config")" != "" ] \
    || fail "Myanonamouse is not an autoconnect server"
  [ "$(awk '/address = "irc.desitorrents.tv"/{inb=1} inb && /autoconnect = "yes"/{print; exit}' "$config")" != "" ] \
    || fail "DesiTorrents is not an autoconnect server"
  assert_contains "$(awk '/address = "irc.desitorrents.tv"/{inb=1} inb {print} inb && /^  },/{exit}' "$config")" \
    'port = "7000";' "DesiTorrents server is not configured on port 7000"
  [ "$(grep -c 'autojoin = "yes"' "$config")" = "2" ] || fail "expected two autojoin = yes channels"
  assert_contains "$(cat "$config")" 'name = "#am-members"; chatnet = "Myanonamouse"; autojoin = "yes";' \
    "#am-members is not an autojoin channel"
  assert_contains "$(cat "$config")" 'name = "#chat-dt"; chatnet = "DesiTorrents"; autojoin = "yes";' \
    "#chat-dt is not an autojoin channel on DesiTorrents"

  # Stale leftovers from the hand-maintained config are gone.
  assert_not_contains "$(cat "$config")" "proxy_address" "stale proxy_address survived"
  assert_not_contains "$(cat "$config")" "ctcp_version_reply" "spoofed ctcp_version_reply survived"
  assert_not_contains "$(cat "$config")" "autodl" "stale autodl window survived"
  assert_not_contains "$(cat "$config")" "mainwindows" "saved 212-column mainwindow geometry survived"
  assert_contains "$(cat "$config")" 'use_proxy = "no";' "use_proxy should stay explicitly off"
  assert_contains "$(cat "$config")" 'theme = "rose-pine-moon";' "theme is not set to rose-pine-moon"
  assert_contains "$(cat "$config")" 'timestamp_format = "%H:%M";' "timestamp format missing"
  assert_contains "$(cat "$config")" 'scrollback_lines = "10000";' "scrollback_lines setting missing"
  assert_contains "$(cat "$config")" 'beep_msg_level = "HILIGHT";' "bell is not restricted to highlights"

  # The five curated scripts land in autorun; tmux-only nicklist does not.
  local scripts
  scripts=$(ls "$dest/.irssi/scripts/autorun" | sort | tr '\n' ' ')
  [ "$scripts" = "adv_windowlist.pl history_search.pl scriptassist.pl trackbar.pl usercount.pl " ] \
    || fail "unexpected autorun script set: $scripts"
  [ -f "$dest/.irssi/rose-pine-moon.theme" ] || fail "theme not installed at ~/.irssi/rose-pine-moon.theme"
  [ ! -e "$dest/.irssi/scripts/autorun/tmux-nicklist-portable.pl" ] || fail "stale tmux nicklist script survived in autorun"
  [ ! -e "$dest/.irssi/scripts/tmux-nicklist-portable.pl" ] || fail "stale tmux nicklist script survived in scripts"

  # A second apply is idempotent (autosendcmd lines are not lost or duplicated).
  HOME="$IRSSI_SCRATCH_HOME" chezmoi apply --source "$ROOT" --destination "$dest" --cache "$IRSSI_SCRATCH_CACHE" --no-tty \
    >/dev/null 2>&1 || fail "second chezmoi apply failed for irssi fixture"
  second_out=$(cat "$config")
  [ "$(printf '%s\n' "$second_out" | grep -c 'autosendcmd =')" = "3" ] || fail "second apply changed the autosendcmd line count"
  [ "$(stat -c '%a' "$config")" = "600" ] || fail "second apply changed config mode away from 600"
  [ "$(compgen -G "$dest/.irssi/config.*" | wc -l)" = "0" ] || fail "unexpected config.* backup created in scratch destination"

  pass "modify_private_config generates a mode-600, five-network TLS config that preserves NickServ and Insaaf autosendcmd lines"
}

test_irssi_pass_fallback_seeds_myanonamouse_autosendcmd() {
  local scratch_home scratch_dest scratch_cache fakebin config
  command -v chezmoi >/dev/null 2>&1 || { echo "skip: chezmoi not found for irssi pass fallback test"; return 0; }

  scratch_home=$(dotfiles_test_tmproot irssi-pass-home)
  scratch_dest=$(dotfiles_test_tmproot irssi-pass-dest)
  scratch_cache=$(dotfiles_test_tmproot irssi-pass-cache)
  fakebin=$(dotfiles_test_tmproot irssi-pass-bin)
  IRSSI_TEST_DIRS+=("$scratch_home" "$scratch_dest" "$scratch_cache" "$fakebin")
  mkdir -p "$scratch_home/.config/dotfiles" "$scratch_dest" "$scratch_cache" "$fakebin"
  cp "$ROOT/env.example" "$scratch_home/.config/dotfiles/env"
  # Stand-in pass program: proves the fallback shape without touching the
  # real password store or any real secret.
  cat > "$fakebin/pass" <<EOF
#!/bin/sh
[ "\$1" = "show" ] && [ "\$2" = "trackers/myanonamouse-irc" ] || exit 1
printf '%s\\n' "$FAKE_PASS_TOKEN"
EOF
  chmod +x "$fakebin/pass"

  PATH="$fakebin:$PATH" HOME="$scratch_home" chezmoi init --source "$ROOT" --destination "$scratch_dest" --cache "$scratch_cache" --no-tty \
    >/dev/null 2>&1 || fail "chezmoi init failed for pass fallback fixture"
  PATH="$fakebin:$PATH" HOME="$scratch_home" chezmoi apply --source "$ROOT" --destination "$scratch_dest" --cache "$scratch_cache" --no-tty \
    >/dev/null 2>&1 || fail "chezmoi apply failed for pass fallback fixture"

  config="$scratch_dest/.irssi/config"
  assert_contains "$(cat "$config")" "autosendcmd = \"/msg NickServ identify $FAKE_PASS_TOKEN\";" \
    "pass fallback did not seed the Myanonamouse autosendcmd line"
  assert_not_contains "$(cat "$config")" "FAKE-OT-TOKEN" "pass fallback should only touch Myanonamouse"

  assert_not_contains "$(cat "$config")" "Insaaf" "pass fallback for Myanonamouse invented DesiTorrents credentials"

  pass "modify_private_config falls back to pass show trackers/myanonamouse-irc for Myanonamouse"
}

test_irssi_pass_fallback_seeds_desitorrents_insaaf() {
  local scratch_home scratch_dest scratch_cache fakebin config
  command -v chezmoi >/dev/null 2>&1 || { echo "skip: chezmoi not found for irssi DesiTorrents pass fallback test"; return 0; }

  scratch_home=$(dotfiles_test_tmproot irssi-dtpass-home)
  scratch_dest=$(dotfiles_test_tmproot irssi-dtpass-dest)
  scratch_cache=$(dotfiles_test_tmproot irssi-dtpass-cache)
  fakebin=$(dotfiles_test_tmproot irssi-dtpass-bin)
  IRSSI_TEST_DIRS+=("$scratch_home" "$scratch_dest" "$scratch_cache" "$fakebin")
  mkdir -p "$scratch_home/.config/dotfiles" "$scratch_dest" "$scratch_cache" "$fakebin"
  cp "$ROOT/env.example" "$scratch_home/.config/dotfiles/env"
  cat > "$fakebin/pass" <<'EOF'
#!/bin/sh
[ "$1" = "show" ] && [ "$2" = "trackers/desitorrents-irc" ] || exit 1
printf '%s\n' 'DT-LOGIN' 'DT-IRC-KEY-123'
EOF
  chmod +x "$fakebin/pass"

  PATH="$fakebin:$PATH" HOME="$scratch_home" chezmoi init --source "$ROOT" --destination "$scratch_dest" --cache "$scratch_cache" --no-tty \
    >/dev/null 2>&1 || fail "chezmoi init failed for DesiTorrents pass fallback fixture"
  PATH="$fakebin:$PATH" HOME="$scratch_home" chezmoi apply --source "$ROOT" --destination "$scratch_dest" --cache "$scratch_cache" --no-tty \
    >/dev/null 2>&1 || fail "chezmoi apply failed for DesiTorrents pass fallback fixture"

  config="$scratch_dest/.irssi/config"
  assert_contains "$(cat "$config")" \
    'autosendcmd = "/msg Insaaf enter #chat-dt DT-LOGIN DT-IRC-KEY-123";' \
    "pass fallback did not seed the DesiTorrents Insaaf autosendcmd line"
  assert_not_contains "$(cat "$config")" "FAKE-MAM-TOKEN" "DesiTorrents fallback should not touch Myanonamouse"

  pass "modify_private_config falls back to the two-line pass entry trackers/desitorrents-irc"
}

test_irssi_pass_fallback_reads_labelled_desitorrents_fields() {
  local scratch_home scratch_dest scratch_cache fakebin config
  command -v chezmoi >/dev/null 2>&1 || { echo "skip: chezmoi not found for irssi labelled DesiTorrents fallback test"; return 0; }

  scratch_home=$(dotfiles_test_tmproot irssi-dttv-home)
  scratch_dest=$(dotfiles_test_tmproot irssi-dttv-dest)
  scratch_cache=$(dotfiles_test_tmproot irssi-dttv-cache)
  fakebin=$(dotfiles_test_tmproot irssi-dttv-bin)
  IRSSI_TEST_DIRS+=("$scratch_home" "$scratch_dest" "$scratch_cache" "$fakebin")
  mkdir -p "$scratch_home/.config/dotfiles" "$scratch_dest" "$scratch_cache" "$fakebin"
  cp "$ROOT/env.example" "$scratch_home/.config/dotfiles/env"
  cat > "$fakebin/pass" <<'EOF'
#!/bin/sh
[ "$1" = "show" ] && [ "$2" = "trackers/desitorrents.tv" ] || exit 1
printf '%s\n' 'URL: https://desitorrents.tv/' 'Username: TV-LOGIN' 'Password: WEBSITE-PASSWORD-DO-NOT-SEND' 'IRC Key: TV-IRC-KEY-456'
EOF
  chmod +x "$fakebin/pass"

  PATH="$fakebin:$PATH" HOME="$scratch_home" chezmoi init --source "$ROOT" --destination "$scratch_dest" --cache "$scratch_cache" --no-tty \
    >/dev/null 2>&1 || fail "chezmoi init failed for labelled DesiTorrents fallback fixture"
  PATH="$fakebin:$PATH" HOME="$scratch_home" chezmoi apply --source "$ROOT" --destination "$scratch_dest" --cache "$scratch_cache" --no-tty \
    >/dev/null 2>&1 || fail "chezmoi apply failed for labelled DesiTorrents fallback fixture"

  config="$scratch_dest/.irssi/config"
  assert_contains "$(cat "$config")" \
    'autosendcmd = "/msg Insaaf enter #chat-dt TV-LOGIN TV-IRC-KEY-456";' \
    "labelled tracker entry did not seed the DesiTorrents Insaaf autosendcmd line"
  assert_not_contains "$(cat "$config")" "WEBSITE-PASSWORD-DO-NOT-SEND" \
    "website password leaked into the generated irssi config"

  pass "modify_private_config reads labelled Username and IRC Key fields from trackers/desitorrents.tv"
}

test_irssi_repo_contains_no_literal_nickserv_secret() {
  local hits
  # A literal autosendcmd credential looks like /msg NickServ identify
  # followed by a non-variable token of 8+ characters. Fixture values live
  # only under tests/ and are excluded.
  hits=$(grep -rnE 'autosendcmd[[:space:]]*=[[:space:]]*"/msg[[:space:]]+NickServ[[:space:]]+(identify|IDENTIFY)[[:space:]]+[A-Za-z0-9+/=_-]{8,}' \
    --exclude-dir=.git --exclude-dir=tests "$ROOT" || true)
  [ -z "$hits" ] || fail "a literal NickServ autosendcmd secret exists in the repo: $hits"

  # The modify script must not carry a hardcoded token either.
  hits=$(grep -rnE '/msg NickServ (identify|IDENTIFY) [A-Za-z0-9+/=_-]{8,}' \
    --exclude-dir=.git --exclude-dir=tests "$ROOT" || true)
  [ -z "$hits" ] || fail "a hardcoded NickServ token exists in the repo: $hits"

  # Likewise, no literal Insaaf enter username/IRC-key pair may be committed;
  # documentation placeholders must be shorter than 8 characters or braced.
  hits=$(grep -rnE '/msg[[:space:]]+Insaaf[[:space:]]+enter[[:space:]]+#chat-dt[[:space:]]+[A-Za-z0-9._@-]{8,}[[:space:]]+[A-Za-z0-9._+=/@:-]{8,}' \
    --exclude-dir=.git --exclude-dir=tests "$ROOT" || true)
  [ -z "$hits" ] || fail "a literal Insaaf username/key pair exists in the repo: $hits"

  pass "no literal NickServ or Insaaf autosendcmd secret is committed in the repository"
}

test_irssi_theme_defines_every_default_abstract() {
  local theme="$ROOT/dot_irssi/rose-pine-moon.theme" missing
  local shipped=/usr/share/irssi/themes/default.theme
  [ -f "$theme" ] || fail "dot_irssi/rose-pine-moon.theme is missing"
  if [ ! -f "$shipped" ]; then
    echo "skip: shipped irssi default theme not found at $shipped"
    return 0
  fi

  extract_abstract_keys() {
    awk '/^abstracts = \{/{inb=1;next} inb && /^\};/{inb=0} inb && /^[ ]*[a-z_]+ =/{gsub(/^[ ]+/,""); split($0,a," ="); print a[1]}' "$1" | sort -u
  }
  missing=$(comm -23 <(extract_abstract_keys "$shipped") <(extract_abstract_keys "$theme"))
  [ -z "$missing" ] || fail "rose-pine-moon.theme is missing default abstracts: $(echo "$missing" | tr '\n' ' ')"

  pass "rose-pine-moon.theme defines every abstract in irssi's shipped default.theme"
}

test_irssi_headless_startup_uses_theme_and_scripts() {
  local dest output theme_out scripts_out servers_out channels_out networks_out session socket_conf
  command -v irssi >/dev/null 2>&1 || { echo "skip: irssi not found for runtime test"; return 0; }
  command -v tmux >/dev/null 2>&1 || { echo "skip: tmux not found for pty runtime test"; return 0; }
  command -v chezmoi >/dev/null 2>&1 || { echo "skip: chezmoi not found for runtime test"; return 0; }

  irssi_scratch_apply runtime
  dest=$IRSSI_SCRATCH_DEST
  session="dotfiles-irssi-test-$$"
  IRSSI_TMUX_SESSION=$session
  socket_conf=$(dotfiles_test_tmproot irssi-tmux-conf)
  IRSSI_TEST_DIRS+=("$socket_conf")
  mkdir -p "$socket_conf"
  printf 'set -g default-terminal "tmux-256color"\n' > "$socket_conf/tmux.conf"

  tmux -L "$session" -f "$socket_conf/tmux.conf" new-session -d -x 140 -y 30 \
    "env -u TMUX irssi --home='$dest/.irssi' --noconnect" \
    || fail "could not start irssi under tmux"

  # Wait for the status window prompt rather than a fixed sleep.
  local ready=0
  for _ in $(seq 1 50); do
    if tmux -L "$session" capture-pane -p 2>/dev/null | grep -q 'function\|Irssi v'; then
      ready=1
      break
    fi
    sleep 0.1
  done
  [ "$ready" = "1" ] || fail "irssi did not reach its startup screen under tmux"

  # Let the autorun scripts register their statusbar item before reading the
  # screen, then query theme, scripts, servers, channels and networks.
  sleep 0.3
  tmux -L "$session" send-keys -l '/set theme'
  sleep 0.1
  tmux -L "$session" send-keys Enter
  sleep 0.4
  theme_out=$(tmux -L "$session" capture-pane -p -S -400)
  assert_contains "$theme_out" "theme rose-pine-moon" "irssi did not report the rose-pine-moon theme"

  tmux -L "$session" send-keys -l '/script list'
  sleep 0.1
  tmux -L "$session" send-keys Enter
  sleep 0.4
  scripts_out=$(tmux -L "$session" capture-pane -p -S -400)
  for name in adv_windowlist history_search scriptassist trackbar usercount; do
    assert_contains "$scripts_out" "$name" "irssi did not load the $name script"
  done
  assert_not_contains "$scripts_out" "tmux_nicklist" "tmux-only nicklist script was loaded"
  assert_not_contains "$scripts_out" "tmux-nicklist" "tmux-only nicklist script was loaded"

  tmux -L "$session" send-keys -l '/server list'
  sleep 0.1
  tmux -L "$session" send-keys Enter
  sleep 0.4
  servers_out=$(tmux -L "$session" capture-pane -p -S -400)
  for addr in irc.myanonamouse.net irc.opentrackers.org irc.desitorrents.tv irc.libera.chat irc.oftc.net; do
    assert_contains "$servers_out" "$addr" "irssi did not list server $addr"
  done
  assert_contains "$servers_out" "autoconnect" "irssi did not list any autoconnect server"

  tmux -L "$session" send-keys -l '/channel list'
  sleep 0.1
  tmux -L "$session" send-keys Enter
  sleep 0.4
  channels_out=$(tmux -L "$session" capture-pane -p -S -400)
  assert_contains "$channels_out" "#chat-dt" "irssi did not list the configured #chat-dt channel"

  tmux -L "$session" send-keys -l '/network list'
  sleep 0.1
  tmux -L "$session" send-keys Enter
  sleep 0.4
  networks_out=$(tmux -L "$session" capture-pane -p -S -400)
  assert_contains "$networks_out" "DesiTorrents:" "irssi did not list the DesiTorrents chatnet"
  assert_not_contains "$servers_out" "irc.dal.net" "stale DALnet server appeared in irssi"
  assert_not_contains "$servers_out" "ssl.efnet.org" "stale EFNet server appeared in irssi"

  output=$(tmux -L "$session" capture-pane -p -S -400)
  assert_not_contains "$output" "Unknown settings" "irssi reported unknown settings in the generated config"
  assert_not_contains "$output" "not found" "irssi reported a missing theme or script"
  assert_not_contains "$output" "Unknown format" "irssi reported an unknown format from the theme"
  assert_not_contains "$output" "Ignoring unknown" "irssi ignored an unknown format from the theme"

  tmux -L "$session" kill-server >/dev/null 2>&1 || true
  IRSSI_TMUX_SESSION=

  pass "irssi starts headless against the generated home with rose-pine-moon, five curated scripts and five TLS servers"
}

test_irssi_modify_config_generates_clean_tls_setup
test_irssi_pass_fallback_seeds_myanonamouse_autosendcmd
test_irssi_pass_fallback_seeds_desitorrents_insaaf
test_irssi_pass_fallback_reads_labelled_desitorrents_fields
test_irssi_repo_contains_no_literal_nickserv_secret
test_irssi_theme_defines_every_default_abstract
test_irssi_headless_startup_uses_theme_and_scripts
