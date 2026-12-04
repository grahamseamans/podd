#!/usr/bin/env bash
# THE START OF A STOCK IMAGE'S POD (a JOB's requires.podd_boot 1): an image podd did not build -- no sshd, no
# /etc/podd-facts.json; first one 2026-12-03, mcr.microsoft.com/playwright:v1.65.1-noble for 2sl-tile's test gate --
# made into an image podd can run (README.md "Images"), at container start. podd (daemon.py Pod.create_environment)
# hands this file to pod.sh create / create-cpu, which sends it as the pod's start command (REST v2 CreatePodRequest
# entrypoint ["/bin/bash", "-c"], cmd [this text]: references/runpod/docs/api-reference-v2/openapi.json
# BaseContainerConfig; migrate-from-v1.mdx: v1's dockerStartCmd is v2's args / cmd). Runs as the container's pid 1,
# as root, in this order:
#   1. what podd needs on a pod and the image lacks (sshd, rsync, tini, procps, awk), installed with apt-get;
#   2. the container's environment written to /etc/environment for ssh sessions (sshd starts them with a clean one);
#   3. the account's keys (RunPod's PUBLIC_KEY, startSsh) in root's authorized_keys, fresh host keys;
#   4. /etc/podd-facts.json {"podd_boot": 1}, BEFORE sshd: podd reads the facts the moment ssh answers;
#   5. sshd; then exec tini as pid 1 (it reaps the jobs podd starts with nohup setsid) over sleep infinity.
# The steps after the slush image's image/start.sh and RunPod's own container-template/start.sh (setup_ssh,
# export_env_vars, sleep infinity). Any failure is said on the container's log (RunPod's) and ends the container:
# RunPod restarts it, and pod.sh create fails the create on the second failed start (watch_the_container), a boot
# failure podd counts as a miss of the set -- never a pod that is up and unreachable.
set -euo pipefail
trap 'echo "boot-stock-image.sh: (╯°□°)╯ FAILED at line $LINENO: $BASH_COMMAND (exit $?); the container ends" >&2' ERR
say() { echo "boot-stock-image.sh: $*"; }
fail() { echo "boot-stock-image.sh: (╯°□°)╯ $*; the container ends" >&2; exit 1; }

[ "$(id -u)" = 0 ] || fail "not root (uid $(id -u)): the image's USER is not root, so nothing can be installed"

# 1. what podd needs (podd-run.sh's header: bash, awk, ps / pkill / pgrep, sshd, rsync; tini for step 5)
missing_packages=()
[ -x /usr/sbin/sshd ] || missing_packages+=(openssh-server)
command -v rsync >/dev/null || missing_packages+=(rsync)
command -v tini >/dev/null || missing_packages+=(tini)
{ command -v ps && command -v pkill && command -v pgrep; } >/dev/null || missing_packages+=(procps)
command -v awk >/dev/null || missing_packages+=(mawk)
command -v setsid >/dev/null || missing_packages+=(util-linux)
if (( ${#missing_packages[@]} )); then
  command -v apt-get >/dev/null || fail "the image lacks ${missing_packages[*]} and has no apt-get to install them"
  say "installing ${missing_packages[*]} (apt-get)"
  install_started_s=$(date +%s)
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends "${missing_packages[@]}" >/dev/null
  say "installed in $(( $(date +%s) - install_started_s )) s"
fi

# 2. the container's environment, for ssh sessions (pam_env reads /etc/environment for each one): without it
# PLAYWRIGHT_BROWSERS_PATH, PATH additions and RunPod's RUNPOD_* would be missing in `ssh pod cmd`. PUBLIC_KEY stays
# out; a value pam_env cannot carry (a newline or a double quote) is said, not silently dropped.
not_for_ssh_sessions=" PUBLIC_KEY HOSTNAME HOME PWD OLDPWD SHLVL _ TERM DEBIAN_FRONTEND "
environment_lines=""
exported=0
for variable_name in $(compgen -e); do
  [[ $not_for_ssh_sessions == *" $variable_name "* ]] && continue
  variable_value=${!variable_name}
  if [[ $variable_value == *$'\n'* || $variable_value == *'"'* ]]; then
    echo "boot-stock-image.sh: (・_・;) NOT exporting $variable_name to ssh sessions: its value has a newline or a double quote" >&2
    continue
  fi
  environment_lines+="$variable_name=\"$variable_value\""$'\n'
  exported=$(( exported + 1 ))
done
printf '%s' "$environment_lines" > /etc/environment
say "$exported variables written to /etc/environment for ssh sessions"

# 3. the account's keys: RunPod injects them as PUBLIC_KEY when the create asks startSsh (pod.sh always does)
[ -n "${PUBLIC_KEY:-}" ] || fail "PUBLIC_KEY is empty (RunPod's startSsh found no account ssh keys): podd could never reach this pod"
mkdir -p /root/.ssh
chmod 700 /root/.ssh
printf '%s\n' "$PUBLIC_KEY" >> /root/.ssh/authorized_keys
chmod 600 /root/.ssh/authorized_keys
ssh-keygen -A

# 4. the facts (README.md "Images"): the one fact a stock image's pod has; podd measures the rest
printf '{"podd_boot": 1}\n' > /etc/podd-facts.json

# 5. sshd, then tini as pid 1 over sleep
mkdir -p /run/sshd
/usr/sbin/sshd
pgrep -x sshd >/dev/null || fail "sshd did not stay up"
say "sshd up; host key fingerprints:"
for host_key in /etc/ssh/ssh_host_*_key.pub; do ssh-keygen -lf "$host_key"; done
say "pod ready (facts: $(cat /etc/podd-facts.json))"
exec tini -- sleep infinity
