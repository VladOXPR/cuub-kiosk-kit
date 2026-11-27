#!/usr/bin/env bash
# Puts the CUUB Pass on sale: points the seeded "CUUB Pass" plan at a live
# Stripe Price and activates it on cuub-api.
#
# Usage: bash activate-membership-plan.sh [price_…]
# The Price must bill exactly AMOUNT_CENTS (default 600 = $6.00) USD every
# month, or cuub-api refuses it. Asks for an ADMIN email and password.
set -euo pipefail

API="${CUUB_API_URL:-https://platform.cuub.tech}"
AMOUNT_CENTS="${AMOUNT_CENTS:-600}"
PLAN_NAME="${PLAN_NAME:-CUUB Pass}"
price="${1:-}"

read -rp "Admin email: " email
IFS= read -rsp "Password: " password
echo
echo "(password: ${#password} characters)"
login="$(python3 -c 'import json,sys; print(json.dumps({"email": sys.argv[1], "password": sys.argv[2]}))' "$email" "$password" |
  curl -sS "$API/auth/login" -H 'Content-Type: application/json' --data-binary @-)"
unset password
token="$(printf '%s' "$login" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["data"]["token"] if d.get("success") else "")')"
if [[ -z "$token" ]]; then
  echo "Login failed: $(printf '%s' "$login" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("error"))')" >&2
  echo "cuub-api says this when no active account has that email, or when an admin's password does not match." >&2
  exit 1
fi
role="$(printf '%s' "$login" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["account"]["role"])')"
echo "Logged in as $role."
[[ "$role" == "ADMIN" ]] || { echo "Subscription plans need an ADMIN account." >&2; exit 1; }

call() { # method path [json body] → prints data, or exits with cuub-api's error
  local out
  out="$(curl -sS -X "$1" "$API$2" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' ${3:+--data-binary "$3"})"
  printf '%s' "$out" | python3 -c '
import json,sys
d=json.load(sys.stdin)
if not d.get("success"): sys.exit("%s %s failed: %s" % (sys.argv[1], sys.argv[2], d.get("error")))
print(json.dumps(d["data"]))' "$1" "$2"
}

show_plans() {
  call GET /subscription-plans | python3 -c '
import json,sys
for p in json.load(sys.stdin):
    print("  %-22s $%.2f/%-5s lost power bank $%.2f  price=%s  active=%s  subscriptions=%s" % (
        p["name"], p["amountCents"]/100, p["interval"], p["buyoutCents"]/100,
        p.get("stripePriceId"), p["active"], p.get("totalSubscriptions")))'
}

echo "Plans on $API:"
show_plans
plan_id="$(call GET /subscription-plans | python3 -c '
import json,sys
plans=[p for p in json.load(sys.stdin) if p["name"]==sys.argv[1]]
print(plans[0]["subscriptionPlanId"] if plans else "")' "$PLAN_NAME")"
[[ -n "$plan_id" ]] || { echo "No plan named \"$PLAN_NAME\"." >&2; exit 1; }

[[ -n "$price" ]] || read -rp "Live Stripe Price ID for \$$(printf '%d.%02d' $((AMOUNT_CENTS / 100)) $((AMOUNT_CENTS % 100)))/month (price_…): " price
[[ "$price" == price_* ]] || { echo "\"$price\" is not a Stripe Price ID (price_…)." >&2; exit 1; }

echo "Setting \"$PLAN_NAME\" to $AMOUNT_CENTS cents/month on $price …"
call PATCH "/subscription-plans/$plan_id" "{\"amountCents\": $AMOUNT_CENTS, \"interval\": \"month\", \"stripePriceId\": \"$price\"}" >/dev/null
echo "Activating …"
call POST "/subscription-plans/$plan_id/activate" >/dev/null
echo "Done. Plans now:"
show_plans
