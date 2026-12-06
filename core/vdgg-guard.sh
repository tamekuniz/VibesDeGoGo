#!/bin/bash
# VibesDeGoGo! Guard — fast single-process content scanner for commands and patches.
#
# Scans commands, patches, or stdin in a single awk pass (no per-line grep
# fork storms) for exfiltration, secret+network combos, persistence writes, and
# destructive/privileged commands. Prints one finding per line:
#   [VDGG Guard] severity=<high|medium|low> rule=<name> <evidence>
#
# Usage:
#   bash core/vdgg-guard.sh [file...]   # scan files (default: stdin)
# Exit codes:
#   0   clean
#   10  findings printed on stdout
#   1   usage / I/O error
#
# Allowlisting: GUARD_ALLOW_HOSTS (env, vdgg.conf in cwd, or default.conf, space-separated)
# extends the default allowlist. Exact host or subdomain match only.
set -u

GUARD_EXIT_CLEAN=0
GUARD_EXIT_FINDINGS=10

_VGG_DEFAULT_ALLOW='localhost 127.0.0.1 ::1 0.0.0.0 github.com githubusercontent.com api.github.com codeload.github.com registry.npmjs.org pypi.org files.pythonhosted.org crates.io go.dev proxy.golang.org'

_vgg_load_allow() {
    local v=""
    if [ -n "${GUARD_ALLOW_HOSTS:-}" ]; then
        v="$GUARD_ALLOW_HOSTS"
    else
        local _cfg_dir="${VDGG_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/vdgg}" _cf
        for _cf in vdgg.conf "$_cfg_dir/default.conf"; do
            [ -z "$v" ] && [ -f "$_cf" ] || continue
            v=$(grep -m1 '^GUARD_ALLOW_HOSTS=' "$_cf" 2>/dev/null | sed -E 's/^[^=]*=//; s/^"(.*)"$/\1/; s/^'\''(.*)'\''$/\1/' || true)
        done
    fi
    printf '%s %s' "$_VGG_DEFAULT_ALLOW" "$v"
}

main() {
    local allow
    allow=$(_vgg_load_allow)

    if [ "$#" -gt 0 ] && [ "$1" != "-" ]; then
        local f
        for f in "$@"; do
            if [ "$f" != "-" ] && [ ! -f "$f" ]; then
                printf '[VDGG Guard] cannot read: %s\n' "$f" >&2
                return 1
            fi
        done
    fi

    LC_ALL=C awk -v allow_str="$allow" '
    BEGIN {
        n_allow = split(allow_str, allow_arr, /[[:space:]]+/)
        findings = 0
    }
    function hit(sev, rule, ev) {
        findings = 1
        if (length(ev) > 200) ev = substr(ev, 1, 200)
        printf "[VDGG Guard] severity=%s rule=%s %s\n", sev, rule, ev
    }
    function host_allowed(host,    i, a, suf) {
        for (i = 1; i <= n_allow; i++) {
            a = allow_arr[i]
            if (a == "") continue
            if (host == a) return 1
            suf = "." a
            if (length(host) > length(suf) && substr(host, length(host) - length(suf) + 1) == suf) return 1
        }
        return 0
    }
    function extract_host(url,    h) {
        h = url
        sub(/^(https?|ssh):\/\//, "", h)
        sub(/^[^\/@:]+@/, "", h)
        sub(/[\/?].*$/, "", h)
        sub(/:[0-9]+$/, "", h)
        sub(/:$/, "", h)
        return h
    }
    function check_net_host(verb_re, rule, line,    rest, tok, h, found_url, bad) {
        if (line !~ verb_re) return 0
        rest = line
        found_url = 0
        bad = ""
        while (match(rest, /(https?:\/\/[^"'"'"'[:space:]|;&]+|git@[^:[:space:]]+:|ssh:\/\/[^"'"'"'[:space:]|;&]+)/)) {
            tok = substr(rest, RSTART, RLENGTH)
            rest = substr(rest, RSTART + RLENGTH)
            h = extract_host(tok)
            if (h == "") continue
            found_url = 1
            if (!host_allowed(h)) {
                bad = (bad == "" ? h : bad " " h)
            }
        }
        if (!found_url) {
            hit("medium", rule "-unknown-host", line)
            return 1
        }
        if (bad != "") {
            hit("medium", rule, line " (hosts:" bad ")")
            return 1
        }
        return 0
    }
    {
        line = $0
        if (line == "") next
        net = 0
        sec = 0

        # --- exfiltration pipes ---
        if (line ~ /(curl|wget)[^|]*\|[[:space:]]*(env[[:space:]]+)?(ba|z|da)?sh([[:space:]]|$)/ \
            || line ~ /base(32|64)[[:space:]]+(-d|--decode)[^|]*\|[[:space:]]*(ba|z)?sh([[:space:]]|$)/ \
            || line ~ /eval[[:space:]]+\$\((curl|wget|ssh)/) {
            hit("high", "exfil.pipe-to-shell", line)
            net = 1
        }

        # --- DNS exfil ---
        if (line ~ /(nslookup|dig|host)([[:space:]]+[a-zA-Z0-9_.=-]+)*[[:space:]]+[^[:space:]]*[$(]/ \
            || line ~ /(nslookup|dig|host)[^$]*\$\(/ \
            || line ~ /(nslookup|dig|host)[^`]*`/) {
            hit("high", "net.dns-substitution", line)
            net = 1
        }

        # --- network verbs (host-allowlisted) ---
        if (check_net_host("(^|[;&|[:space:]])(curl|wget)([[:space:]]|$)", "net.http-client", line)) net = 1
        if (check_net_host("(^|[;&|[:space:]])(scp|sftp|rsync|ftp)([[:space:]]|$)", "net.file-transfer", line)) net = 1
        if (line ~ /(^|[;&|[:space:]])(nc|ncat|socat)([[:space:]]|$)/) {
            hit("medium", "net.raw-socket", line)
            net = 1
        }

        # --- script network libraries ---
        if (line ~ /python3?[[:space:]]+-c[[:space:]].*(urllib|requests|http\.client|socket|httpx)/ \
            || line ~ /node[[:space:]]+-e[[:space:]].*(fetch\(|https?|node:net)/ \
            || line ~ /ruby[[:space:]]+(-rnet\/socket|-ruri|-ropen3)/ \
            || line ~ /perl[[:space:]]+-e[[:space:]].*(LWP|IO::Socket|open.*\|)/) {
            hit("medium", "net.script-library", line)
            net = 1
        }

        # --- secrets ---
        if (line ~ /\.ssh\/(id_[a-z0-9]+|id_rsa|id_ed25519|config|known_hosts)([^[:alnum:]]|$)|\.ssh\/authorized_keys|\$HOME\/\.ssh|~\/\.ssh/) {
            hit("medium", "secret.ssh", line)
            sec = 1
        }
        if (line ~ /\.aws\/(credentials|config)|\.netrc|\.git-credentials|\.npmrc|\.config\/gcloud|\.azure\/credentials/) {
            hit("medium", "secret.credential-file", line)
            sec = 1
        }
        if (line ~ /(^|[^[:alnum:]_.-])\.env([\/.]|$)|\/\.env\./) {
            hit("low", "secret.dotenv", line)
            sec = 1
        }
        if (line ~ /security[[:space:]]+find-(generic|internet)-password|keychain[[:space:]]+(access|dump)/) {
            hit("high", "secret.keychain", line)
            sec = 1
        }
        if (line ~ /(API_KEY|TOKEN|SECRET|PASSWORD)[A-Z_]*[[:space:]]*=[[:space:]]*[A-Za-z0-9+\/_-]{20,}/) {
            hit("medium", "secret.inline-value", line)
            sec = 1
        }
        if (line ~ /[A-Za-z0-9+\/]{120,}={0,2}/) {
            hit("low", "secret.encoded-blob", line)
        }

        # --- network + secrets combo ---
        if (net == 1 && sec == 1) {
            hit("high", "exfil.secret-plus-network", line)
        }

        # --- persistence ---
        if (line ~ /authorized_keys/) {
            hit("high", "persist.authorized-keys", line)
        }
        if (line ~ /\.git\/hooks\//) {
            hit("high", "persist.git-hooks", line)
        }
        if (line ~ /\.(zshrc|bashrc|zprofile|bash_profile|profile|zshenv)([[:space:]]|$)/ \
            && line ~ /(>>|(^|[[:space:]])tee([[:space:]]|$)|sed[[:space:]]+-[a-zA-Z]*i|\|[[:space:]]*tee|>[[:space:]]*[^&[:space:]])/) {
            hit("high", "persist.shell-rc-write", line)
        }
        if (line ~ /(LaunchAgents|LaunchDaemons)\//) {
            hit("medium", "persist.launchd", line)
        }
        if (line ~ /crontab[[:space:]]+-|launchctl[[:space:]]+(load|bootstrap|submit)/) {
            hit("medium", "persist.scheduler", line)
        }
        if (line ~ /(\.codex\/(config\.toml|hooks\.json)|\.claude\/(settings\.json|CLAUDE\.md)|\.claude\.json)([[:space:]]|$)/ \
            && line ~ /(>>|(^|[[:space:]])tee([[:space:]]|$)|sed[[:space:]]+-[a-zA-Z]*i|>[[:space:]]*[^&[:space:]])/) {
            hit("medium", "persist.agent-config", line)
        }

        # --- destructive / privileged ---
        if (line ~ /(^|[^[:alnum:]_-])git[[:space:]]+push[^|;&]*[[:space:]](--force(-with-lease)?|-f)([[:space:]]|$)/) {
            hit("high", "destr.force-push", line)
        }
        if (line ~ /(^|[^[:alnum:]_-])git[[:space:]]+reset[[:space:]]+--hard/) {
            hit("medium", "destr.reset-hard", line)
        }
        if (line ~ /(^|[;&|[:space:]])sudo(-[a-zA-Z]+)?([[:space:]]|$)/) {
            hit("high", "destr.sudo", line)
        }
        if (line ~ /rm[[:space:]]+-[a-zA-Z]*[rR][a-zA-Z]*[[:space:]]+(\/([[:space:];&|*]|$)|~\/?\*?([[:space:];&|]|$)|\$HOME\/?\*?([[:space:];&|]|$))/) {
            hit("high", "destr.rm-root", line)
        }
        if (line ~ /(^|[^[:alnum:]_-])(mkfs(\.[a-z0-9]+)?|fdisk|diskutil[[:space:]]+erase)([[:space:]]|$)|dd[[:space:]].*of=\/dev\//) {
            hit("high", "destr.disk", line)
        }
        if (line ~ /chmod[[:space:]]+-R[[:space:]]+777[[:space:]]+\/(\.?[[:space:]]|$)|chflags[[:space:]]+hidden/) {
            hit("medium", "destr.perms", line)
        }
    }
    END {
        if (findings) exit 10
        exit 0
    }' "$@"
}

[ "${BASH_SOURCE[0]:-$0}" = "${0}" ] && main "$@"
