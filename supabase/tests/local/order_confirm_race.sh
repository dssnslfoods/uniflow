#!/usr/bin/env bash
# Two sessions at once, which a pgTAP file (one transaction) cannot show: confirming a PO and
# writing its lines must wait for each other. Run by scripts/db-test-local.sh on its throwaway
# database, with that psql command line as arguments; it commits data.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PSQL=("$@" -t -A)
total=0 bad=0
check() { # <got> <expected> <label>
  total=$((total + 1))
  if [ "$1" = "$2" ]; then echo "ok $total - $3"; else bad=$((bad + 1)); printf 'not ok %s - %s\n# got: %s\n# expected: %s\n' "$total" "$3" "$1" "$2"; fi
}
q() { "${PSQL[@]}" -c "$1" | tail -1; }

"${PSQL[@]}" -f "$HERE/../helpers/auth.sql" >/dev/null
"${PSQL[@]}" >/dev/null <<'SQL'
begin;
select tests.member(tests.tenant(tests.user('owner@race.test'), 'RACE'), tests.user('sup@race.test'), '{supervisor}');
select tests.login(tests.user('sup@race.test'));
insert into app.customers (code, name) values ('R1', 'ลูกค้า');
insert into app.sales_orders (customer_id, customer_po_no, due_date)
select id, po, current_date + 14 from app.customers, unnest(array['R-A', 'R-B', 'R-C', 'R-D', 'R-E']) po;
insert into app.sales_order_items (sales_order_id, line_no, description, qty)
select id, n, customer_po_no || n, 100 from app.sales_orders, generate_series(1, 2) n where customer_po_no <> 'R-B' or n = 1;
commit;
SQL

as_sup() { printf "begin; select tests.login(tests.user('sup@race.test')); %s" "$1"; }
po() { printf "(select id from app.sales_orders where customer_po_no = '%s')" "$1"; }
# Runs SQL as the supervisor and reports 'ok', 'blocked' (gave up on a lock) or the error text.
try() { # <sql> [lock_timeout]
  local out
  if out="$("${PSQL[@]}" -c "set lock_timeout = '${2:-0}'; $(as_sup "$1; commit;")" 2>&1)"; then echo ok
  elif grep -q 'lock timeout' <<<"$out"; then echo blocked
  elif grep -q 'deadlock' <<<"$out"; then echo deadlock
  else grep -oE '(order|auth)\.[a-z_]+' <<<"$out" | head -1 || echo "$out"; fi
}
# Starts a transaction that runs SQL, then stays open for <seconds>; returns once it is holding.
HOLD=
hold() { # <sql> <seconds>
  PGAPPNAME=race_hold "${PSQL[@]}" -c "$(as_sup "$1; select pg_sleep($2); commit;")" >/dev/null &
  HOLD=$!
  for _ in $(seq 100); do
    [ "$(q "select count(*) from pg_stat_activity where datname = current_database() and application_name = 'race_hold' and wait_event = 'PgSleep'")" = 1 ] && return
    sleep 0.05
  done
  echo "# the holding session never got there"; return 1
}

hold "update app.sales_order_items set qty = 1 where sales_order_id = $(po R-A) and line_no = 1" 1.5
check "$(try "update app.sales_order_items set qty = 2 where sales_order_id = $(po R-A) and line_no = 2" 300ms)" ok 'two people edit different lines of a draft at once'
check "$(try "select api.confirm_sales_order($(po R-A))" 300ms)" blocked 'confirm waits for an edit in progress'
wait "$HOLD"
check "$(q "select status from app.sales_orders where customer_po_no = 'R-A'")" draft 'and did not confirm meanwhile'

hold "delete from app.sales_order_items where sales_order_id = $(po R-B)" 1
check "$(try "select api.confirm_sales_order($(po R-B))")" "order.no_items" 'confirm sees that the last line was just deleted'
wait "$HOLD"

hold "update app.sales_order_items set sales_order_id = $(po R-D), line_no = 9 where sales_order_id = $(po R-C) and line_no = 1" 1.5
check "$(try "select api.confirm_sales_order($(po R-C))" 300ms)" blocked 'confirm waits for a line being moved out'
check "$(try "select api.confirm_sales_order($(po R-D))" 300ms)" blocked 'and for a line being moved in'
wait "$HOLD"

hold "select api.confirm_sales_order($(po R-E))" 1
check "$(try "update app.sales_order_items set qty = 1 where sales_order_id = $(po R-E) and line_no = 1")" order.not_draft 'an edit that waited for a confirm is refused'
wait "$HOLD"
hold "select api.confirm_sales_order($(po R-C))" 1
check "$(try "update app.sales_order_items set sales_order_id = $(po R-A), line_no = 8 where sales_order_id = $(po R-C)")" order.not_draft 'so is a move out'
wait "$HOLD"
hold "select api.confirm_sales_order($(po R-D))" 1
check "$(try "insert into app.sales_order_items (sales_order_id, line_no, description, qty) values ($(po R-D), 7, 'x', 1)")" order.not_draft 'and a new line'
wait "$HOLD"
check "$(q "select string_agg(distinct qty::int::text, ',') from app.sales_order_items where sales_order_id = $(po R-E)")" 100 'the confirmed quantities are unchanged'

"${PSQL[@]}" -c 'drop schema tests cascade' >/dev/null 2>&1
[ "$bad" -eq 0 ]
