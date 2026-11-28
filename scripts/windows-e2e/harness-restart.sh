#!/bin/bash
# mac harness'i temiz restart eder — zombi/eski process'leri oldurur.
# RIFLO_IDENTITY_FILE sayesinde restart'ta AYNI peer id korunur (reconnect
# recovery testi bunu gerektirir); pair trust keychain'de kalici.
set -e
pkill -f RifloE2EHarness 2>/dev/null || true
sleep 1
cd "$(dirname "$0")/../../apps/apple/RifloMac"
RIFLO_IDENTITY_FILE=/tmp/riflo-harness-identity.key RIFLO_TRUST_FILE=/tmp/riflo-harness-trust.txt .build/debug/RifloE2EHarness --advertise > /tmp/harness-out.log 2>&1 &
sleep 3
PIN=$(cat /tmp/riflo-test-pin 2>/dev/null)
PEER=$(cat /tmp/riflo-test-peer 2>/dev/null)
echo "harness canli — pin: $PIN peer: ${PEER:0:8}…"
