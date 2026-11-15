#!/bin/bash
# Submit a Slurm job on a remote cluster over SSH and block until it has finished.
#
# Used by the GPU detection processes (modules/spotiflow.nf, modules/cellfinder.nf): Nextflow's
# slurm executor only talks to the local scheduler (Jed), so these processes submit to Kuma
# themselves. Input and output must be on a filesystem shared by both clusters (/work).
#
#   remote_sbatch.sh -H <host> -s <sbatch script> [-e VAR=VALUE]... [-m <dir to create>]
#                    [-r <resubmits on TIMEOUT/NODE_FAIL/PREEMPTED>] -- <job arguments>
#
# Exits 0 only when the (last) job ends COMPLETED. A resubmitted job must resume from its own
# checkpoint (cellfinder_detect.py does).
#
# Written for `bash -ue` without pipefail: a SIGPIPE from `head` must not abort the script.
# ssh uses -n so it never reads the task's stdin.
set -u

HOST=""; SCRIPT=""; EXPORTS="ALL"; MKDIR=""; RESUBMITS=0
POLL="${REMOTE_SBATCH_POLL_SECONDS:-120}"
while getopts "H:s:e:m:r:" opt; do
    case $opt in
        H) HOST=$OPTARG ;;
        s) SCRIPT=$OPTARG ;;
        e) EXPORTS="$EXPORTS,$OPTARG" ;;
        m) MKDIR=$OPTARG ;;
        r) RESUBMITS=$OPTARG ;;
        *) echo "usage: $0 -H host -s script [-e VAR=VAL] [-m dir] [-r n] -- args"; exit 2 ;;
    esac
done
shift $((OPTIND - 1))
[ "${1:-}" = "--" ] && shift
if [ -z "$HOST" ] || [ -z "$SCRIPT" ]; then echo "ERROR: -H and -s are required"; exit 2; fi

SSH="ssh -n -o BatchMode=yes -o ConnectTimeout=30"
REMOTE_CMD="sbatch --parsable --export=$(printf '%q' "$EXPORTS") $(printf '%q ' "$SCRIPT" "$@")"
if [ -n "$MKDIR" ]; then REMOTE_CMD="mkdir -p $(printf '%q' "$MKDIR") && $REMOTE_CMD"; fi

submit() {
    # Many brains submitting at once hit the remote sshd rate limit (MaxStartups ->
    # "kex_exchange_identification: Connection closed"): stagger and retry with backoff + jitter.
    # The --parsable job id is the only line starting with digits.
    local out id attempt
    sleep $((RANDOM % 20))
    for attempt in 1 2 3 4 5 6 7 8; do
        out=$($SSH "$HOST" "$REMOTE_CMD" 2>&1) || true
        id=$(printf '%s\n' "$out" | grep -oE '^[0-9]+' | head -1 || true)
        if [ -n "$id" ]; then echo "$id"; return 0; fi
        echo "submit attempt $attempt failed; output:" >&2
        printf '%s\n' "$out" >&2
        sleep $((attempt * 15 + RANDOM % 15))
    done
    return 1
}

final_state() {
    # Poll until the job leaves the queue: only conclude "done" when ssh succeeded AND squeue
    # returned nothing (transient ssh failures retry). Progress goes to stderr, the final
    # sacct state to stdout.
    local id=$1 state final="" try
    while true; do
        state=$($SSH "$HOST" "squeue -h -j $id -o %T" 2>/dev/null || echo __SSHFAIL__)
        if [ "$state" = "__SSHFAIL__" ]; then
            echo "  [$(date +%H:%M:%S)] ssh poll failed; retrying" >&2
            sleep "$POLL"; continue
        fi
        [ -z "$state" ] && break
        echo "  [$(date +%H:%M:%S)] job $id: $state" >&2
        sleep "$POLL"
    done
    for try in 1 2 3 4 5; do   # sacct can lag behind squeue
        final=$($SSH "$HOST" "sacct -j $id -n -X -o State" 2>/dev/null | head -1 | tr -d ' ' || true)
        [ -n "$final" ] && break
        sleep 15
    done
    echo "$final"
}

echo "Submitting $SCRIPT on $HOST"
echo "  arguments: $*"
attempt=0
while true; do
    JOBID=$(submit) || { echo "ERROR: failed to submit on $HOST after retries"; exit 1; }
    echo "$HOST job id: $JOBID (Slurm log on $HOST: ~/logs/$JOBID.out / .err)"
    echo "$JOBID" >> remote_job_ids.txt
    FINAL=$(final_state "$JOBID")
    echo "job $JOBID final state: $FINAL"
    case "$FINAL" in
        COMPLETED) exit 0 ;;
        TIMEOUT*|NODE_FAIL*|PREEMPTED*)
            if [ "$attempt" -lt "$RESUBMITS" ]; then
                attempt=$((attempt + 1))
                echo "resubmitting ($attempt/$RESUBMITS); the job resumes from its checkpoint"
                continue
            fi ;;
    esac
    echo "ERROR: job $JOBID ended as '$FINAL' (logs on $HOST: ~/logs/$JOBID.out and .err)"
    exit 1
done
