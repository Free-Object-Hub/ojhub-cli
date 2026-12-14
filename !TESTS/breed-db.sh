#!/usr/bin/env bash
# ojhub: поиск (все каналы) + лайки + новости/опросы + комментарии.
# ТОЛЬКО свой dev-инстанс: при наличии токенов ПИШЕТ в БД (лайки, комменты, новости, опросы).
# Всё созданное удаляется в конце (CLEAN=0 - оставить).
#
# Без токенов: гостевой поиск + проверка, что все write-эндпоинты отвечают "Access denied".
# С токенами:  OJHUB_UT=<User-Token> OJHUB_DT=<Device-Static> ./search_likes_news.sh
#
# Переменные:
#   BASE             http://127.0.0.1:80
#   OJHUB_UT/DT      токен пользователя / device static (заголовки User-Token, Device-Static)
#   OJHUB_GDPS       id проекта, которым владеет этот юзер (нужен для новостей и опросов)
#   OJHUB_UT2/DT2    второй юзер (не владелец): проверка прав (IDOR) на опросы, комменты, новости
#   OJHUB_SEARCH_WORD  слово из названия существующего проекта/вики (иначе берётся автоматически)
#   WRITES=0         не писать в БД даже с токенами
#   CLEAN=0          не удалять созданное
#   PAR=50           параллельность в нагрузочных блоках
#   R=...            зафиксировать случайный суффикс (для сравнения прогонов)
#
# Сравнение MariaDB и SQLite (одинаковые данные, одинаковый R):
#   R=1 BASE=http://127.0.0.1:8081 ./search_likes_news.sh | grep -E '^(PASS|FAIL|RES)' > sqlite.txt
#   R=1 BASE=http://127.0.0.1:8082 ./search_likes_news.sh | grep -E '^(PASS|FAIL|RES)' > mysql.txt
#   diff mysql.txt sqlite.txt

# нужна UTF-8 локаль, где bash умеет менять регистр кириллицы (${x^^}); берём первую подходящую
for _l in "${LC_ALL:-}" en_US.UTF-8 C.UTF-8 ru_RU.UTF-8 en_US.utf8 C.utf8 ru_RU.utf8; do
  [[ -n "$_l" ]] || continue
  if [[ "$(LC_ALL=$_l bash -c 'x=привет; printf %s "${x^^}"' 2>/dev/null)" == "ПРИВЕТ" ]]; then export LC_ALL="$_l"; break; fi
done
BASE="${BASE:-http://127.0.0.1:80}"
API="$BASE/server/133"
UA="ojhub-search-test/1.0"
R="${R:-$RANDOM$RANDOM}"
UT="${OJHUB_UT:-}"; DT="${OJHUB_DT:-}"
UT2="${OJHUB_UT2:-}"; DT2="${OJHUB_DT2:-}"
GDPS="${OJHUB_GDPS:-}"
WORD="${OJHUB_SEARCH_WORD:-}"
WRITES="${WRITES:-1}"
CLEAN="${CLEAN:-1}"
PAR="${PAR:-50}"
T="$(mktemp -d)"
: > "$T/leaks"; : > "$T/errtxt"
pass=0; fail=0
H=()
MADE_NEWS=(); MADE_COMM=()

# LEAK (считаем как находку): паники, пути, SQL-движок и ошибки схемы - то, что выдаёт баг миграции или инфраструктуру
LEAK_RE='goroutine|panic|runtime error|\.go:[0-9]+|/home/|/usr/|nil pointer|database is locked|SQLITE|SQL logic error|no such (table|column|function)|constraint failed|near "[^"]*": syntax error|mysql|SQL syntax|Error 1[0-9]{3}'
# ERRTXT (справочно): обычный текст Go-ошибок в ответе (open source, секрета нет), но 500 вместо 404/гостя - уже баг логики
ERRTXT_RE='sql:|strconv\.|failed to get|find error|Error with user'
JSONRE='^(\{|\[|null)'

as_guest() { H=(); }
as_user()  { H=(-H "User-Token: $UT" -H "Device-Static: $DT"); }
as_user2() { H=(-H "User-Token: $UT2" -H "Device-Static: $DT2"); }

cleanup() {
  if [[ "$CLEAN" == 1 && "$WRITES" == 1 && -n "$UT" && -n "$DT" ]]; then
    as_user
    local c n
    for c in "${MADE_COMM[@]}"; do curl -s -o /dev/null -m 10 "${H[@]}" "$API/delete/comment.php?ide=$c"; done
    for n in "${MADE_NEWS[@]}"; do curl -s -o /dev/null -m 10 "${H[@]}" "$API/delete/newsPost.php?ide=$n"; done
  fi
  rm -rf "$T"
}
trap cleanup EXIT

body() {
  local out; out=$(curl -sS -m 30 -A "$UA" "$@" 2>&1)
  if [[ "$out" =~ $LEAK_RE ]]; then echo "!!! LEAK: ${out:0:200}" >&2; echo x >> "$T/leaks"
  elif [[ "$out" =~ $ERRTXT_RE ]]; then echo "~~~ ERRTXT: ${out:0:120}" >&2; echo x >> "$T/errtxt"; fi
  printf '%s' "$out"
}
code() { curl -s -o /dev/null -m 30 -A "$UA" -w '%{http_code}' "$@"; }

# GET/POST с form-параметрами вида k=v (url-encode делает curl), заголовки авторизации берутся из H
GET()  { local p="$1"; shift; local a=() x; for x in "$@"; do a+=(--data-urlencode "$x"); done
         body -G "${H[@]}" "$API/$p.php" "${a[@]}"; }
POST() { local p="$1"; shift; local a=() x; for x in "$@"; do a+=(--data-urlencode "$x"); done
         body -X POST "${H[@]}" "$API/$p.php" "${a[@]}"; }
S()    { GET search/new "$@"; }

# класс ответа: для сравнения прогонов и параллельных пачек
cls() {
  local s="$1"
  if [[ -z "$s" ]]; then echo "(пусто)"
  elif [[ "$s" =~ $JSONRE ]]; then echo json
  elif [[ "$s" =~ ^-?[0-9]+$ ]]; then echo "num:$s"
  else echo "${s:0:50}"; fi
}
res()   { echo "RES  $1 => $2"; }
probe() { res "$1" "$(cls "$2")"; }

expect() { # name regex actual
  if [[ "$3" =~ $2 ]]; then echo "PASS  $1"; pass=$((pass+1))
  else echo "FAIL  $1  => [${3:0:160}]"; fail=$((fail+1)); fi
}
expect_eq() { # name a b
  if [[ "$2" == "$3" ]]; then echo "PASS  $1"; pass=$((pass+1))
  else echo "FAIL  $1  => [${2:0:80}] != [${3:0:80}]"; fail=$((fail+1)); fi
}
section() { echo; echo "=== $* ==="; }

# --- разбор ответов без jq ---
ids()   { grep -oE '"[a-z][0-9]+": ?\{' | tr -dc '0-9\n'; }               # ключи OrderedMap: "c12":{
sig()   { ids | sort -n | cksum | cut -d' ' -f1; }
likes_col() { sed -E "s/.*\[(-?[0-9]+),(-?[0-9]+),(-?[0-9]+)\].*/\\$1/" ; }   # $1 = 1|2|3
col_of() { grep -oE '"likes":\[-?[0-9]+,-?[0-9]+,-?[0-9]+\]' | likes_col "$1"; }
sorted_desc() { local f="$T/sd"; cat > "$f"; diff -q "$f" <(sort -rn "$f") >/dev/null; }
sorted_asc()  { local f="$T/sa"; cat > "$f"; diff -q "$f" <(sort -n "$f") >/dev/null; }
nonascii() { [[ -n "$(printf '%s' "$1" | LC_ALL=C tr -d '\000-\177')" ]]; }
lk() { local s="${1#[}"; echo "${s%%,*}"; }
dk() { local s="${1%]}"; echo "${s##*,}"; }
rep() { local i out=""; for ((i=0;i<$2;i++)); do out+="$1"; done; printf '%s' "$out"; }

par() { # N команда... : N параллельных запросов, сводка по классам ответов
  local n="$1" i; shift
  for i in $(seq 1 "$n"); do ( cls "$("$@")" > "$T/par_$i" ) & done
  wait
  cat "$T"/par_* 2>/dev/null | sort | uniq -c | sort -rn | head -6
  rm -f "$T"/par_*
}

HAVE_AUTH=0
[[ -n "$UT" && -n "$DT" ]] && HAVE_AUTH=1
HAVE_AUTH2=0
[[ -n "$UT2" && -n "$DT2" ]] && HAVE_AUTH2=1

# ---------- PREFLIGHT ----------
section "PREFLIGHT"
as_guest
out=$(S channel=0 method=0); echo "search: ${out:0:150}"
if [[ ! "$out" =~ $JSONRE ]]; then
  echo "ПРЕФЛАЙТ ПРОВАЛЕН: поиск не вернул JSON: [${out:0:200}]"
  echo "проверь BASE/маршрут: curl -v '$API/search/new.php?channel=0'"
  exit 1
fi
G=$(S channel=0 method=0 | ids | head -1)
WIKI=$(S channel=-1 method=0 | ids | head -1)
VAC=$(S channel=-5 method=0 | ids | head -1)
NEWS0=$(GET content/newsAll page=0 | grep -oE '^\[\[[0-9]+' | tr -d '[')
echo "найдено: gdps=${G:-нет} wiki=${WIKI:-нет} vac=${VAC:-нет} news=${NEWS0:-нет}"
if (( HAVE_AUTH )); then
  as_user
  out=$(GET likesT)
  if [[ ! "$out" =~ ^\{ ]]; then
    echo "ТОКЕНЫ НЕ ПОДОШЛИ (likesT: [${out:0:60}]): авторизованные блоки отключены"
    HAVE_AUTH=0
  else echo "авторизация: ЕСТЬ"; fi
else echo "авторизация: НЕТ (OJHUB_UT/OJHUB_DT не заданы)"; fi
(( HAVE_AUTH )) && [[ -n "$UT2" && -n "$DT2" ]] && echo "второй юзер: ЕСТЬ"
CANWRITE=0; (( HAVE_AUTH && WRITES )) && CANWRITE=1
as_guest

# ---------- 1. ПОИСК: каналы x сортировки ----------
section "ПОИСК: каналы x методы"
# каналы: -5 вакансии, -2 гайды (нужен wikiId), -1 вики, 0..3 проекты, 9 = "прочее" (старые клиенты)
for ch in -5 -2 -1 0 1 2 3 9; do
  for m in 0 1 2 3 4; do
    out=$(S "channel=$ch" "method=$m" "wikiId=${WIKI:-1}")
    expect "search channel=$ch method=$m: JSON" "$JSONRE" "$out"
  done
  out=$(S "channel=$ch" method=0 "wikiId=${WIKI:-1}")
  if [[ "$ch" == -2 ]]; then   # гайды отдаются массивом строк, а не map с ключами - хэшируем тело целиком
    res "search channel=$ch method=0 body" "$(echo "$out" | cksum | cut -d' ' -f1)"
  else
    res "search channel=$ch method=0 ids" "$(echo "$out" | sig)"
  fi
done
probe "search без channel"     "$(S method=0)"
probe "search channel=abc"     "$(S channel=abc)"
probe "search channel=-2 без wikiId" "$(S channel=-2)"
probe "search channel=-2 wikiId=abc" "$(S channel=-2 wikiId=abc)"
probe "search channel=-2 wikiId=99999999999999999999" "$(S channel=-2 wikiId=99999999999999999999)"
probe "search channel=0&channel=1 (pollution)" "$(S channel=0 channel=1)"
probe "wiki/getWikis" "$(GET wiki/getWikis page=0)"
probe "vacans/getAll" "$(GET vacans/getAll page=0)"
for c in PUT DELETE; do probe "search метод $c (код)" "$(code -X $c "$API/search/new.php?channel=0")"; done
probe "search POST-body игнорируется?" "$(POST search/new channel=1 name=zzzzzz | head -c 40)"

section "ПОИСК: порядок и пагинация (инварианты, не зависят от ничьих)"
for ch in 0 1 2 3 -1; do
  o0=$(S "channel=$ch" method=0)
  expect "ch=$ch method=0: id строго по убыванию" '^ok$' "$(echo "$o0" | ids | sorted_desc && echo ok || echo bad)"
  ol=$(S "channel=$ch" method=1 | col_of 1)
  [[ $(echo "$ol" | wc -l) -ge 2 && -n "$ol" ]] && \
    expect "ch=$ch method=1: likes по убыванию" '^ok$' "$(echo "$ol" | sorted_desc && echo ok || echo bad)"
  od=$(S "channel=$ch" method=2 | col_of 2)
  [[ $(echo "$od" | wc -l) -ge 2 && -n "$od" ]] && \
    expect "ch=$ch method=2: disls по возрастанию" '^ok$' "$(echo "$od" | sorted_asc && echo ok || echo bad)"
  p0=$(S "channel=$ch" method=0 page=0 | ids); p1=$(S "channel=$ch" method=0 page=1 | ids)
  expect "ch=$ch: нет дублей id внутри страницы" '^0$' "$(echo "$p0" | sort | uniq -d | wc -l | tr -d ' ')"
  if [[ $(echo "$p0" | grep -c .) -eq 9 && -n "$p1" ]]; then
    expect_eq "ch=$ch: страница 1 начинается с последнего элемента страницы 0 (9 + 8 новых)" \
      "$(echo "$p0" | tail -1)" "$(echo "$p1" | head -1)"
  fi
  expect "ch=$ch: на странице <=9 элементов" '^[0-9]$' "$(echo "$p0" | grep -c .)"
done
for pg in -1 0 1 2 5 100 1000000 abc 1e3 0x10 9223372036854775807 9223372036854775806 99999999999999999999; do
  probe "search page=$pg" "$(S channel=0 method=0 "page=$pg")"
done
echo "[ИНФО] page=922337203685477580x: page*8 переполняет int64 -> OFFSET отрицательный:"
echo "       MariaDB даёт синтаксическую ошибку, SQLite молча трактует как 0 - расхождение видно в RES"

section "ПОИСК: name (регистр, юникод, wildcard, инъекции)"
W_ASCII=""; W_CYR=""
if [[ -n "$WORD" ]]; then
  if nonascii "$WORD"; then W_CYR="$WORD"; else W_ASCII="$WORD"; fi
else
  set -f
  while IFS= read -r t; do
    for w in $t; do
      [[ ${#w} -ge 3 && "$w" != *\\* && "$w" != *'&'* && "$w" != *%* && "$w" != *_* ]] || continue
      if nonascii "$w"; then [[ -z "$W_CYR" ]] && W_CYR="$w"; else [[ -z "$W_ASCII" ]] && W_ASCII="$w"; fi
    done
  done < <({ S channel=0 method=0; S channel=-1 method=0; } | grep -oE '"title": ?"[^"]*"' | sed -E 's/^"title": ?"//; s/"$//')
  set +f
fi
echo "слова для теста: ASCII='${W_ASCII:-нет}'  КИРИЛЛИЦА='${W_CYR:-нет}'"

name_case() { # слово метка
  local w="$1" lbl="$2" ch ex v vv ran=0 cp
  [[ "${w^^}" != "$w" || "${w,,}" != "$w" ]] || { echo "SKIP  $lbl: в этой локали нет смены регистра ($LC_ALL)"; return; }
  cp="${w:0:1}"; cp="${cp^^}${w:1}"
  for ch in 0 -1; do
    ex=$(S "channel=$ch" method=0 "name=$w" | ids | sort -n | tr '\n' ' ')
    [[ -z "$ex" ]] && continue
    ran=1
    res "name=$w ch=$ch ($lbl) ids" "$(echo "$ex" | cksum | cut -d' ' -f1)"
    for v in "${w,,}" "${w^^}" "$cp"; do
      [[ "$v" == "$w" ]] && continue
      vv=$(S "channel=$ch" method=0 "name=$v" | ids | sort -n | tr '\n' ' ')
      expect_eq "$lbl ch=$ch: name='$v' == name='$w' (регистронезависимость)" "$ex" "$vv"
    done
  done
  (( ran )) || echo "SKIP  $lbl: слово '$w' не нашлось ни в проектах канала 0, ни в вики"
}
[[ -n "$W_ASCII" ]] && name_case "$W_ASCII" "ASCII"
[[ -n "$W_CYR"   ]] && name_case "$W_CYR"   "КИРИЛЛИЦА"
[[ -z "$W_ASCII$W_CYR" ]] && echo "SKIP  нет ни одного слова: задай OJHUB_SEARCH_WORD"
echo "[ИНФО] FAIL на КИРИЛЛИЦА = LOWER()/LIKE в SQLite работают только для ASCII (нужна своя collation/функция)"

base=$(S channel=0 method=0 | sig)
res "name=% (LIKE-wildcard) == без name?" "$([[ $(S channel=0 method=0 'name=%' | sig) == "$base" ]] && echo да || echo нет)"
res "name=_ == без name?"                 "$([[ $(S channel=0 method=0 'name=_' | sig) == "$base" ]] && echo да || echo нет)"
probe "name='\\'"   "$(S channel=0 'name=\')"
probe "name=%25%"   "$(S channel=0 'name=%25')"
for pl in "' OR '1'='1" "admin'--" "x'; DROP TABLE gdpses;--" '" OR ""="' "' UNION SELECT 1,2,3--" \
          "' AND SLEEP(2)-- -" "') OR randomblob(1000000)-- -" '<script>alert(1)</script>' '../../../etc/passwd' \
          '${jndi:ldap://x/a}' '{{7*7}}' '%00' $'a\r\nSet-Cookie: x=1' '🔥🔥🔥' 'ＡＤＭＩＮ' $'\xff\xfe'; do
  for ch in 0 -1 -2 -5; do
    out=$(S "channel=$ch" "wikiId=${WIKI:-1}" "name=$pl")
    expect "sqli/мусор в name [${pl:0:25}] ch=$ch: JSON, без утечек" "$JSONRE" "$out"
  done
done
head -c 200000 /dev/zero | tr '\0' 'A' > "$T/bigname"
probe "name 200KB" "$(body -G "$API/search/new.php" --data-urlencode channel=0 --data-urlencode "name@$T/bigname" | head -c 60)"

section "ПОИСК: теги и ОС (битовая маска)"
for tg in 0 1 2 3 10 30 31 32 33 62 63 64 65 100 -1 abc; do
  probe "tags[]=$tg" "$(S channel=0 method=0 "tags[]=$tg")"
  res "ids tags[]=$tg" "$(S channel=0 method=0 "tags[]=$tg" | sig)"
done
probe "tags[]=1&tags[]=2&os[]=3" "$(S channel=0 'tags[]=1' 'tags[]=2' 'os[]=3')"
res "маска 1<<31..33 (INT vs 64-бит)" "31:$(S channel=0 'tags[]=32' | sig) 32:$(S channel=0 'tags[]=33' | sig)"
echo "[ИНФО] tags[]>=32: в MariaDB mask может быть INT (32 бита), в SQLite целое 64-битное - смотри расхождение RES"

# ---------- 2. ГОСТЬ: write-эндпоинты закрыты ----------
section "ГОСТЬ: write-эндпоинты (Access denied)"
WEPS="send/like send/dislike send/comment send/commentModify delete/comment send/newsPost send/newsModify delete/newsPost
content/polls/vote send/polls/results send/polls/stop send/polls/custom send/polls/customs send/polls/customDelete likesT"
as_guest
for ep in $WEPS; do
  expect "guest POST $ep" '^Access denied$' "$(POST "$ep")"
done
H=(-H "User-Token: ' OR '1'='1" -H "Device-Static: ' OR '1'='1")
for ep in $WEPS; do
  expect "sqli-токены $ep" '^Access denied$' "$(POST "$ep" ide=1 type=0 text=xxxxxxxxxxxx newsId=1 mask=1)"
done
H=(-H "User-Token: $(head -c 60000 /dev/zero | tr '\0' T)" -H "Device-Static: $(head -c 60000 /dev/zero | tr '\0' D)")
expect "токены по 60KB: likesT" '^Access denied$' "$(POST likesT)"
H=()
expect "legacy-токены в форме с SQLi: likesT" '^Access denied$' "$(POST likesT "token=' OR 1=1-- -" "device=' OR 1=1-- -")"
if (( HAVE_AUTH )); then
  H=(-H "User-Token: $UT" -H "Device-Static: wrong-device-$R")
  expect "верный токен + чужой device: likesT" '^Access denied$' "$(POST likesT)"
  H=(-H "User-Token: wrong-token-$R" -H "Device-Static: $DT")
  expect "чужой токен + верный device: likesT" '^Access denied$' "$(POST likesT)"
  as_guest
fi
echo "--- протухший токен в поиске вакансий (channel=-5 читает юзера по токену) ---"
H=(-H "User-Token: stale-$R")
out=$(S channel=-5 method=0)
expect "channel=-5 + протухший токен: поиск не падает (гость-выдача)" "$JSONRE" "$out"
out=$(GET vacans/getAll page=0)
expect "vacans/getAll + протухший токен: не падает" "$JSONRE" "$out"
as_guest

# ---------- 3. ГОСТЬ: комментарии и новости (чтение) ----------
section "ЧТЕНИЕ: комментарии"
for ty in 0 1 2 3 4 5 6 -1 abc; do
  probe "fetchComms type=$ty id=${G:-1}" "$(GET content/fetchComms "type=$ty" "id=${G:-1}" page=0)"
done
for id in 0 -1 abc 2147483647 99999999999999999999; do
  probe "fetchComms type=0 id=$id" "$(GET content/fetchComms type=0 "id=$id" page=0)"
done
for pg in -5 0 1 2 100 9223372036854775807 abc; do
  probe "fetchComms page=$pg" "$(GET content/fetchComms type=0 "id=${G:-1}" "page=$pg")"
done
out=$(GET content/fetchComms type=0 "id=${G:-1}" page=0)
expect "fetchComms: JSON-массив" '^\[' "$out"
expect "fetchComms: не больше 11 элементов (10 + маркер)" '^([0-9]|1[01])$' \
  "$(echo "$out" | grep -oE '\[[0-9]+,"' | wc -l | tr -d ' ')"

section "ЧТЕНИЕ: новости"
for pg in 0 1 2 -1 abc 9223372036854775807; do
  probe "newsAll page=$pg" "$(GET content/newsAll "page=$pg")"
done
expect "newsAll: JSON-массив" '^\[' "$(GET content/newsAll page=0)"
for id in "${G:-1}" 0 -1 abc 2147483647; do
  probe "news (по проекту) id=$id" "$(GET content/news "id=$id" page=0)"
done
probe "news без id" "$(GET content/news page=0)"
for id in "${NEWS0:-1}" 0 -1 abc 2147483647 99999999999999999999; do
  probe "newsC id=$id" "$(GET content/newsC "id=$id")"
done
if [[ -n "$NEWS0" ]]; then
  out=$(GET content/newsC "id=$NEWS0")
  expect "newsC: есть gdps и comments" '"gdps":\{.*"comments":\[' "$out"
  expect "newsC: 13-й элемент новости (poll) на месте" '"n'"$NEWS0"'":\[[0-9]+,.*\]' "$out"
fi

# ---------- 4. АВТОРИЗОВАННЫЕ БЛОКИ ----------
if (( ! HAVE_AUTH )); then
  section "АВТОРИЗОВАННЫЕ БЛОКИ"
  echo "SKIP: нет токенов (OJHUB_UT и OJHUB_DT) - лайки, комментарии, новости и опросы не тестируются"
else
as_user

section "LIKEST (чтение, юзер)"
out=$(GET likesT)
expect "likesT: все ключи на месте" '^\{"c":\[.*"f":\[.*"g":\[.*"n":\[.*"p":\[.*"polls":\{.*"subs":\[.*"v":\[.*"w":\[' "$out"
echo "likesT: ${out:0:200}"
for i in 1 2 3; do expect_eq "likesT идемпотентен ($i)" "$out" "$(GET likesT)"; done

likes_occ() { # key id : сколько раз id встречается в массиве likesT[key] (знак = лайк/дизлайк)
  GET likesT | grep -oE "\"$1\":\[[^]]*\]" | sed 's/^[^[]*\[//; s/\]$//' | tr ',' '\n' | tr -d '-' | grep -cx "$2"
}

like_state() { # key id -> like | disl | none (в likesT значение = id * type: лайк = -id, дизлайк = +id)
  local arr; arr=$(GET likesT | grep -oE "\"$1\":\[[^]]*\]" | sed 's/^[^[]*\[//; s/\]$//' | tr ',' '\n')
  if echo "$arr" | grep -qx -- "-$2"; then echo like
  elif echo "$arr" | grep -qx -- "$2"; then echo disl
  else echo none; fi
}

section "ЛАЙКИ: парсинг параметров (без записи)"
for ty in 0 1 2 3 4 5 6 7 8 9 10 11 12 99 -1 abc ''; do
  probe "like type=$ty ide=2147483000 (несуществующий)" "$(POST send/like ide=2147483000 "type=$ty")"
done
for id in abc '' 0 -1 1e3 99999999999999999999 ' '; do
  probe "like ide='$id' type=0" "$(POST send/like "ide=$id" type=0)"
done
probe "like без параметров" "$(POST send/like)"
probe "dislike type=2 ide=2147483000" "$(POST send/dislike ide=2147483000 type=2)"
probe "like через GET-query" "$(GET send/like ide=2147483000 type=0)"
probe "like ide дважды (pollution)" "$(body -X POST "${H[@]}" "$API/send/like.php" -d 'ide=2147483000&ide=1&type=0')"
echo "[ИНФО] у несуществующего id UPDATE затрагивает 0 строк, INSERT лайка проходит, SELECT счётчика -> 'sql: no rows' -> 500 с текстом ошибки (LEAK выше)"

like_cycle() { # метка type id ключ-в-likesT ; стартует с чистого состояния и возвращает исходное
  local L="$1" ty="$2" id="$3" key="$4" st c1 c2 c3 c4 d1 d2 dl
  st=$(like_state "$key" "$id")
  [[ "$st" != none ]] && POST send/like "ide=$id" "type=$ty" >/dev/null      # снять уже стоящий лайк/дизлайк
  c1=$(POST send/like "ide=$id" "type=$ty"); c2=$(POST send/like "ide=$id" "type=$ty")
  c3=$(POST send/like "ide=$id" "type=$ty"); c4=$(POST send/like "ide=$id" "type=$ty")
  expect "$L: like -> [likes,disls]" '^\[-?[0-9]+,-?[0-9]+\]$' "$c1"
  if [[ "$c1" =~ ^\[-?[0-9]+,-?[0-9]+\]$ ]]; then
    expect_eq "$L: 3-й like == 1-му (toggle)" "$c1" "$c3"
    expect_eq "$L: 4-й like == 2-му (toggle)" "$c2" "$c4"
    dl=$(( $(lk "$c1") - $(lk "$c2") )); (( dl < 0 )) && dl=$(( -dl ))
    expect "$L: like двигает счётчик ровно на 1 (Δ=$dl)" '^1$' "$dl"
    d1=$(POST send/dislike "ide=$id" "type=$ty"); d2=$(POST send/dislike "ide=$id" "type=$ty")
    expect_eq "$L: dislike x2 возвращает исходное состояние" "$c4" "$d2"
    dl=$(( $(dk "$d1") - $(dk "$d2") )); (( dl < 0 )) && dl=$(( -dl ))
    expect "$L: dislike двигает disls ровно на 1 (Δ=$dl)" '^1$' "$dl"
    POST send/like "ide=$id" "type=$ty" >/dev/null; d2=$(POST send/dislike "ide=$id" "type=$ty")
    expect_eq "$L: like -> dislike (ЗАКРЕПЛЕНО: второй вызов снимает лайк)" "$c4" "$d2"
  fi
  [[ "$(like_state "$key" "$id")" != none ]] && POST send/like "ide=$id" "type=$ty" >/dev/null
  case "$st" in                                                              # вернуть как было
    like) POST send/like    "ide=$id" "type=$ty" >/dev/null ;;
    disl) POST send/dislike "ide=$id" "type=$ty" >/dev/null ;;
  esac
}
like_race() { # метка type id ключ-в-likesT ; стартует с чистого состояния и возвращает исходное
  local L="$1" ty="$2" id="$3" key="$4" n i st
  st=$(like_state "$key" "$id")
  [[ "$st" != none ]] && POST send/like "ide=$id" "type=$ty" >/dev/null
  par 20 POST send/like "ide=$id" "type=$ty" >/dev/null
  n=$(likes_occ "$key" "$id")
  expect "$L: после 20 параллельных like у юзера <=1 строки лайка (=$n)" '^[01]$' "$n"
  for i in 1 2 3 4 5 6; do
    n=$(likes_occ "$key" "$id"); (( n > 0 )) || break
    POST send/like "ide=$id" "type=$ty" >/dev/null
  done
  case "$st" in
    like) POST send/like    "ide=$id" "type=$ty" >/dev/null ;;
    disl) POST send/dislike "ide=$id" "type=$ty" >/dev/null ;;
  esac
}

if (( CANWRITE )); then
  section "ЛАЙКИ: проект / вики / вакансия"
  if [[ -n "$G" ]];    then like_cycle "проект $G" 0 "$G" p; like_race "проект $G" 0 "$G" p; fi
  if [[ -n "$WIKI" ]]; then like_cycle "вики $WIKI" 8 "$WIKI" w; fi
  if [[ -n "$VAC" ]];  then like_cycle "вакансия $VAC" 11 "$VAC" v; fi
  if [[ -n "$NEWS0" ]];then like_cycle "новость $NEWS0" 2 "$NEWS0" n; like_race "новость $NEWS0" 2 "$NEWS0" n; fi
else
  section "ЛАЙКИ"; echo "SKIP: WRITES=0"
fi

# ---- КОММЕНТАРИИ ----
section "КОММЕНТАРИИ"
if (( CANWRITE )) && [[ -n "$G" ]]; then
  expect "comment: короткий текст -> -4" '^-4$' "$(POST send/comment "ide=$G" type=0 text=short)"
  expect "comment: без ide -> Invalid id" 'Invalid id' "$(POST send/comment type=0 text=xxxxxxxxxxxx)"
  expect "comment: ide=0 -> Invalid id" 'Invalid id' "$(POST send/comment ide=0 type=0 text=xxxxxxxxxxxx)"
  echo "--- гонка рейт-лимита: $((PAR>20?20:PAR)) параллельных send/comment, лимит 5 минут на юзера ---"
  N=$((PAR>20?20:PAR))
  for i in $(seq 1 "$N"); do
    ( POST send/comment "ide=$G" type=0 "text=RACE$R-$i comment для теста, можно удалять" > "$T/cs_$i" ) &
  done
  wait
  rm -f "$T"/cs_*
  lst=$(GET content/fetchComms type=0 "id=$G" page=0)
  cnt=$(echo "$lst" | grep -o "RACE$R-" | wc -l | tr -d ' ')
  MY=$(echo "$lst" | grep -oE "\[[0-9]+,\"[^\"]*\",\"RACE$R-" | grep -oE '^\[[0-9]+' | tr -d '[')
  for c in $MY; do MADE_COMM+=("$c"); done
  if [[ "$cnt" == 0 ]]; then
    echo "SKIP  лимит 5 минут уже выбран прошлым прогоном (RamDB userCommRate:<uid>): тесты правки/лайка/удаления ниже пропущены"
  else
    echo "добавлено комментариев из $N параллельных: $cnt (ожидание: 1)"
    expect "рейт-лимит не пробивается гонкой (добавлено $cnt)" '^1$' "$cnt"
    CID=$(echo "$MY" | head -1)
    expect "id своего комментария найден" '^[0-9]+$' "$CID"
    if [[ -n "$CID" ]]; then
      expect "modify: короткий текст -> -4" '^-4$' "$(POST send/commentModify "id=$CID" text=short)"
      probe "modify: 5 кириллических букв = 10 байт (порог по байтам, не по символам)" "$(POST send/commentModify "id=$CID" text='Приве')"
      expect "modify: id=abc -> Invalid id" 'Invalid id' "$(POST send/commentModify id=abc text=xxxxxxxxxxxx)"
      probe "modify: несуществующий id" "$(POST send/commentModify id=2147483000 text=xxxxxxxxxxxx)"
      U='Привет мир 🔥 <b>жир</b> '"'"'q'"'"' "dq" \ back & amp %s ${x} `bt`'
      out=$(POST send/commentModify "id=$CID" "text=$U")
      expect_eq "modify: ответ - исходный текст как есть" "$U" "$out"
      lst=$(GET content/fetchComms type=0 "id=$G" page=0)
      expect "round-trip: кириллица и эмодзи сохранились" 'Привет мир 🔥' "$lst"
      expect "round-trip: < > экранированы (html.EscapeString + JSON), сырого <b> нет" '^ok$' \
        "$([[ "$lst" == *'u0026lt;b'* && "$lst" != *'<b>'* ]] && echo ok || echo bad)"
      head -c 1000000 /dev/zero | tr '\0' 'A' > "$T/bigc"
      probe "modify: 1MB текста (лимита длины нет?)" "$(body -X POST "${H[@]}" "$API/send/commentModify.php" --data-urlencode "id=$CID" --data-urlencode "text@$T/bigc" | head -c 40)"
      head -c 2000000 /dev/zero | tr '\0' B > "$T/bigc2"
      probe "modify: 2MB в form" "$(body -X POST "${H[@]}" "$API/send/commentModify.php" --data-urlencode "id=$CID" --data-urlencode "text@$T/bigc2" | head -c 40)"
      POST send/commentModify "id=$CID" text="Нормальный текст комментария $R" >/dev/null
      like_cycle "комментарий $CID" 3 "$CID" c
      like_race "комментарий $CID" 3 "$CID" c
      echo "--- права: чужой юзер ---"
      if (( HAVE_AUTH2 )); then
        as_user2
        expect "чужой modify -> -3" '^-3$' "$(POST send/commentModify "id=$CID" text=xxxxxxxxxxxxxx)"
        expect "чужой delete -> -1" '^-1$' "$(GET delete/comment "ide=$CID")"
        as_user
      else echo "SKIP  нет OJHUB_UT2/DT2"; fi
    fi
  fi
  for pg in 0 1 2; do probe "comments после записи page=$pg" "$(GET content/fetchComms type=0 "id=$G" "page=$pg")"; done
  for c in "${MADE_COMM[@]}"; do
    expect "delete своего комментария $c -> id" "^$c\$" "$(GET delete/comment "ide=$c")"
  done
  if [[ -n "${MADE_COMM[0]}" ]]; then
    probe "delete повторно (уже нет)" "$(GET delete/comment "ide=${MADE_COMM[0]}")"
  fi
  MADE_COMM=()
  probe "delete ide=abc" "$(GET delete/comment ide=abc)"
else
  echo "SKIP: нужны WRITES=1 и хотя бы один проект в поиске"
fi

# ---- НОВОСТИ И ОПРОСЫ ----
section "НОВОСТИ И ОПРОСЫ"
mknews() { # title text [--form-string ...]
  local t="$1" x="$2"; shift 2
  body -X POST "${H[@]}" "$API/send/newsPost.php" --form-string "gdps=$GDPS" \
    --form-string "title=$t" --form-string "text=$x" "$@"
}
made() { [[ "$1" =~ ^[0-9]+$ ]] && MADE_NEWS+=("$1"); }
poll_args() { # m h days x опции...
  local m="$1" h="$2" d="$3" x="$4"; shift 4
  printf -- '--form-string\0pollM=%s\0--form-string\0pollH=%s\0--form-string\0pollDays=%s\0--form-string\0pollX=%s\0' "$m" "$h" "$d" "$x"
  local o; for o in "$@"; do printf -- '--form-string\0pollOpt[]=%s\0' "$o"; done
}
mkpoll() { # title m h days x опции...
  local t="$1"; shift
  local -a a=(); while IFS= read -r -d '' x; do a+=("$x"); done < <(poll_args "$@")
  mknews "$t" "Текст опроса $R для теста" "${a[@]}"
}
newsrows() { local o; for o in 1 2 3 4 5 6; do o=$(GET content/news "id=$GDPS" page=0); [[ "$o" == *"[$1,\""* ]] && { echo ok; return; }; sleep 2; done; echo missing; }

if (( CANWRITE )) && [[ -n "$GDPS" ]]; then
  expect "newsPost: нет gdps -> JSON code -7" '"code":"-7"' "$(body -X POST "${H[@]}" "$API/send/newsPost.php" --form-string title=t --form-string text=t)"
  for bad in abc 0 -1 99999999999999999999; do
    expect "newsPost: gdps=$bad -> -7" '"code":"-7"' "$(body -X POST "${H[@]}" "$API/send/newsPost.php" --form-string "gdps=$bad" --form-string title=t --form-string text=t)"
  done
  expect "newsPost: нет title/text -> -7" '"code":"-7"' "$(body -X POST "${H[@]}" "$API/send/newsPost.php" --form-string "gdps=$GDPS")"
  OTHER=""; for c in $(S channel=0 method=0 | ids); do [[ "$c" != "$GDPS" ]] && { OTHER="$c"; break; }; done
  if [[ -n "$OTHER" ]]; then
    expect "newsPost: чужой проект $OTHER -> -2" '^-2$' "$(body -X POST "${H[@]}" "$API/send/newsPost.php" --form-string "gdps=$OTHER" --form-string title=t --form-string text=t)"
  else echo "SKIP  нет чужого проекта для проверки прав"; fi

  N0=$(mknews "Plain $R" "Обычная новость без опроса $R"); made "$N0"
  expect "newsPost: обычная новость -> id" '^[0-9]+$' "$N0"
  XS='<script>alert(1)</script> '"'"'q'"'"' "dq" & Привет 🔥'
  NX=$(mknews "T<i>$R" "$XS"); made "$NX"
  expect "newsPost: текст с разметкой -> id" '^[0-9]+$' "$NX"
  if [[ -n "$NX" ]]; then
    out=$(GET content/newsC "id=$NX")
    expect "newsC: кириллица и эмодзи на месте" 'Привет 🔥' "$out"
    expect "newsC: сырых <script> и <i> нет (экранировано)" '^ok$' "$([[ "$out" != *'<script>'* && "$out" != *'<i>'* && "$out" == *'u0026lt;script'* ]] && echo ok || echo bad)"
  fi
  head -c 1000000 /dev/zero | tr '\0' 'A' > "$T/bign"
  r=$(body -X POST "${H[@]}" "$API/send/newsPost.php" --form-string "gdps=$GDPS" --form-string "title=Big $R" -F "text=<$T/bign"); made "$r"; probe "newsPost: текст 1MB (лимита нет? TEXT в MariaDB?)" "$(echo "$r" | head -c 40)"
  r=$(mknews "$(rep Ж 5000)" "x текст $R"); made "$r"; probe "newsPost: title 5000 символов" "$(echo "$r" | head -c 40)"

  echo "--- валидация опроса ---"
  for spec in "2 0 1 0" "0 3 1 0" "0 0 0 0" "0 0 366 0" "0 0 abc 0"; do
    expect "poll валидация [m h days x = $spec]: -7" '"code":"-7"' "$(mkpoll "V $R" $spec Да Нет)"
  done
  expect "poll: пустая опция -> -7" '"code":"-7"' "$(mkpoll "V $R" 0 0 1 0 Да '   ')"
  expect "poll: 32 опции -> -7" '"code":"-7"' "$(mkpoll "V $R" 0 0 1 0 $(seq 1 32))"
  expect "poll: 1501 символ (бюджет 1500) -> -7" '"code":"-7"' "$(mkpoll "V $R" 0 0 1 0 "$(rep ж 1501)")"
  r=$(mkpoll "V $R" 0 0 1 0 $(seq 1 31)); made "$r"; expect "poll: 31 опция -> id" '^[0-9]+$' "$r"
  r=$(mkpoll "V $R" 0 0 1 0 "$(rep ж 1400)"); made "$r"; probe "poll: 1400 символов (размер строки news.poll<=2048)" "$(echo "$r" | head -c 30)"
  r=$(mkpoll "V $R" 1 2 365 1); made "$r"; expect "poll: только community choice, без опций -> id" '^[0-9]+$' "$r"

  echo "--- опрос P1: множественный (m=1), результаты открыты (h=0), community choice (x=1), 4 опции ---"
  P1=$(mkpoll "Poll1 $R" 1 0 1 1 Да Нет Воздержался 'Свой вариант 🔥'); made "$P1"
  expect "poll P1 создан" '^[0-9]+$' "$P1"
  echo "--- опрос P2: одиночный (m=0), результаты скрыты (h=1), 3 опции ---"
  P2=$(mkpoll "Poll2 $R" 0 1 1 0 A B C); made "$P2"
  expect "poll P2 создан" '^[0-9]+$' "$P2"

  if [[ -n "$P1" && -n "$P2" && -n "$N0" ]]; then
    out=$(GET content/newsC "id=$P1")
    expect "newsC P1: параметры опроса m=1,x=1 и опции" '"m":1.*"x":1.*Свой вариант' "$out"
    expect "newsRows: новость P1 появилась в списке проекта (кэш 10с)" '^ok$' "$(newsrows "$P1")"
    expect "newsAll: новость P1 видна" '^ok$' "$(for i in 1 2 3 4 5 6; do GET content/newsAll page=0 | grep -q "\[$P1,\"" && { echo ok; break; }; sleep 2; done)"

    echo "--- голосование P1 (h=0: в ответ идут счётчики) ---"
    expect "vote P1 mask=1 -> [1,0,0,0]"   '^\[1,0,0,0\]$' "$(POST content/polls/vote "newsId=$P1" mask=1)"
    expect "vote P1 mask=2 (смена голоса, UPSERT) -> [0,1,0,0]" '^\[0,1,0,0\]$' "$(POST content/polls/vote "newsId=$P1" mask=2)"
    expect "vote P1 mask=3 (несколько) -> [1,1,0,0]" '^\[1,1,0,0\]$' "$(POST content/polls/vote "newsId=$P1" mask=3)"
    expect "vote P1 mask=15 -> [1,1,1,1]" '^\[1,1,1,1\]$' "$(POST content/polls/vote "newsId=$P1" mask=15)"
    expect "likesT: polls[n$P1]=15" "\"n$P1\":15" "$(GET likesT)"
    expect "vote P1 mask=0 (снять) -> [0,0,0,0]" '^\[0,0,0,0\]$' "$(POST content/polls/vote "newsId=$P1" mask=0)"
    expect "vote: mask=16 (больше опций) -> -7" '^-7$' "$(POST content/polls/vote "newsId=$P1" mask=16)"
    expect "vote: mask=-1 -> -7" '^-7$' "$(POST content/polls/vote "newsId=$P1" mask=-1)"
    expect "vote: mask=abc -> -7" '^-7$' "$(POST content/polls/vote "newsId=$P1" mask=abc)"
    expect "vote: newsId=abc -> -7" '^-7$' "$(POST content/polls/vote newsId=abc mask=1)"
    expect "vote: несуществующая новость -> -6" '^-6$' "$(POST content/polls/vote newsId=2147483000 mask=1)"
    expect "vote: новость без опроса -> -6" '^-6$' "$(POST content/polls/vote "newsId=$N0" mask=1)"
    echo "--- голосование P2 (одиночный, h=1: на успех пустое тело) ---"
    expect "vote P2 mask=3 (два бита в одиночном) -> -7" '^-7$' "$(POST content/polls/vote "newsId=$P2" mask=3)"
    expect "vote P2 mask=1 -> пусто (успех)" '^$' "$(POST content/polls/vote "newsId=$P2" mask=1)"
    expect "vote P2 mask=2 (смена) -> пусто" '^$' "$(POST content/polls/vote "newsId=$P2" mask=2)"
    expect "results P2 владельцу -> [0,1,0]" '^\[0,1,0\]$' "$(POST send/polls/results "newsId=$P2")"
    expect "newsC P2: счётчики публично скрыты (h=1, не закрыт)" '^ok$' "$(out=$(GET content/newsC "id=$P2"); [[ "$out" != *'"r":['* ]] && echo ok || echo bad)"
    expect "results: newsId=abc -> -7" '^-7$' "$(POST send/polls/results newsId=abc)"
    expect "results: нет опроса -> -6" '^-6$' "$(POST send/polls/results "newsId=$N0")"

    echo "--- гонка голосов: $((PAR>30?30:PAR)) параллельных vote одного юзера в P2 (одиночный) ---"
    NV=$((PAR>30?30:PAR))
    for i in $(seq 1 "$NV"); do ( POST content/polls/vote "newsId=$P2" "mask=$((1 << (i % 3)))" > /dev/null ) & done
    wait
    out=$(POST send/polls/results "newsId=$P2")
    sum=$(echo "$out" | tr -dc '0-9,' | tr ',' '+' | bc 2>/dev/null)
    expect "после гонки у юзера ровно 1 голос (сумма=$sum, $out)" '^1$' "$sum"
    expect "likesT polls[n$P2] - одно значение 1/2/4" "\"n$P2\":[124][,}]" "$(GET likesT)"
    POST content/polls/vote "newsId=$P2" mask=0 >/dev/null

    echo "--- свои ответы (community choice, P1) ---"
    expect "custom P1 'Привет' -> пусто" '^$' "$(POST send/polls/custom "newsId=$P1" text='Привет')"
    expect "custom P1 заменить (UPSERT) -> пусто" '^$' "$(POST send/polls/custom "newsId=$P1" text='  Другой ответ 🔥  ')"
    out=$(POST send/polls/customs "newsId=$P1" after=0)
    expect "customs: структура (ключи items/next/top, порядок любой)" '^ok$' "$([[ "$out" == *'"items":'* && "$out" == *'"next":'* && "$out" == *'"top":'* ]] && echo ok || echo bad)"
    expect "customs: после двух записей одна строка (уникальность newsId+userId)" '^1$' "$(echo "$out" | grep -o '"id":' | wc -l | tr -d ' ')"
    expect "customs: текст обрезан по краям и без потерь юникода" '"txt":"Другой ответ 🔥"' "$out"
    expect "custom: 201 символ -> -9" '^-9$' "$(POST send/polls/custom "newsId=$P1" "text=$(rep я 201)")"
    expect "custom: 200 символов -> пусто" '^$' "$(POST send/polls/custom "newsId=$P1" "text=$(rep я 200)")"
    expect "custom: P2 (x=0) -> -4" '^-4$' "$(POST send/polls/custom "newsId=$P2" text=abc)"
    expect "custom: newsId=abc -> -7" '^-7$' "$(POST send/polls/custom newsId=abc text=abc)"
    expect "custom: нет опроса -> -6" '^-6$' "$(POST send/polls/custom "newsId=$N0" text=abc)"
    for i in $(seq 1 20); do ( POST send/polls/custom "newsId=$P1" "text=ответ $i" >/dev/null ) & done; wait
    out=$(POST send/polls/customs "newsId=$P1" after=0)
    expect "custom: после 20 параллельных у юзера по-прежнему 1 строка" '^1$' "$(echo "$out" | grep -o '"id":' | wc -l | tr -d ' ')"
    CIDP=$(echo "$out" | grep -oE '"id":[0-9]+' | head -1 | grep -oE '[0-9]+')
    expect "customs: after=999999999 -> пустые items" '"items":(\[\]|null)' "$(POST send/polls/customs "newsId=$P1" after=999999999)"
    probe "customs: after=abc" "$(POST send/polls/customs "newsId=$P1" after=abc)"
    probe "customs: P2 (x=0)"  "$(POST send/polls/customs "newsId=$P2")"
    expect "customDelete -> пусто" '^$' "$(POST send/polls/customDelete "newsId=$P1" "id=$CIDP")"
    expect "customs: после удаления items пусты" '"items":(\[\]|null)' "$(POST send/polls/customs "newsId=$P1" after=0)"
    expect "custom пустой text снимает ответ -> пусто" '^$' "$(POST send/polls/custom "newsId=$P1" text='   ')"
    probe "customDelete несуществующий id" "$(POST send/polls/customDelete "newsId=$P1" id=2147483000)"

    echo "--- права второго юзера (на отдельном опросе P3: если права дырявые, остальные тесты не пострадают) ---"
    if (( ! HAVE_AUTH2 )); then echo "SKIP  нет OJHUB_UT2/DT2"
    else
      P3=$(mkpoll "Poll3 $R" 0 0 1 1 X Y); made "$P3"
      expect "poll P3 создан" '^[0-9]+$' "$P3"
      f0=$fail
      as_user2
      expect "юзер2: vote (голосовать можно всем; до починки upsert будет -8)" '^\[[0-9,]+\]$' "$(POST content/polls/vote "newsId=$P3" mask=1)"
      expect "юзер2: results -> -2" '^-2$' "$(POST send/polls/results "newsId=$P3")"
      expect "юзер2: customs -> -2" '^-2$' "$(POST send/polls/customs "newsId=$P3")"
      expect "юзер2: customDelete -> -2" '^-2$' "$(POST send/polls/customDelete "newsId=$P3" id=1)"
      expect "юзер2: newsModify -> -2"   '^-2$' "$(POST send/newsModify "id=$P3" "gdps=$GDPS" title=hack text=hack)"
      expect "юзер2: stop -> -2"    '^-2$' "$(POST send/polls/stop "newsId=$P3")"
      expect "юзер2: newsDelete -> -1"   '^-1$' "$(GET delete/newsPost "ide=$P3")"
      as_user
      if (( fail > f0 )); then
        echo "ВНИМАНИЕ: юзер2 прошёл проверки прав на проекте $GDPS. Либо у него есть доступ (author/soowners/priority>0), либо CheckGdpsAccess врёт:"
        echo "  sqlite3 ojhub.db \"SELECT ID, author FROM gdpses WHERE ID=$GDPS; SELECT * FROM soowners WHERE gdpsId=$GDPS; SELECT userId, priority FROM users WHERE token='$UT2';\""
      fi
    fi

    echo "--- правка новости ---"
    out=$(POST send/newsModify "id=$N0" "gdps=$GDPS" title="Новый заголовок $R" text="Новый текст 🔥 <b>x</b> $R")
    expect "newsModify -> [\"title\",\"text\"]" '^\["Новый заголовок' "$out"
    expect "newsC: правка применилась" "Новый текст 🔥" "$(GET content/newsC "id=$N0")"
    expect "newsModify: пустой title -> пустое тело" '^$' "$(POST send/newsModify "id=$N0" "gdps=$GDPS" title= text=x)"
    expect "newsModify: gdps=abc -> Invalid gdps id" 'Invalid gdps id' "$(POST send/newsModify "id=$N0" gdps=abc title=t text=t)"
    expect "newsModify: id=abc -> Invalid news id" 'Invalid news id' "$(POST send/newsModify id=abc "gdps=$GDPS" title=t text=t)"
    probe "newsModify: несуществующий id" "$(POST send/newsModify id=2147483000 "gdps=$GDPS" title=t text=t)"
    probe "newsModify GET (должен быть POST)" "$(GET send/newsModify "id=$N0" "gdps=$GDPS" title=t text=t)"

    echo "--- закрытие опроса P1 ---"
    POST content/polls/vote "newsId=$P1" mask=5 >/dev/null
    out=$(POST send/polls/stop "newsId=$P1")
    expect "stop P1 -> финальные счётчики" '^\[[0-9]+,[0-9]+,[0-9]+,[0-9]+\]$' "$out"
    expect "stop повторно -> -3" '^-3$' "$(POST send/polls/stop "newsId=$P1")"
    expect "vote после закрытия -> -3" '^-3$' "$(POST content/polls/vote "newsId=$P1" mask=1)"
    expect "custom после закрытия -> -3" '^-3$' "$(POST send/polls/custom "newsId=$P1" text=abc)"
    expect_eq "results после закрытия == ответу stop" "$out" "$(POST send/polls/results "newsId=$P1")"
    expect "newsC: опрос помечен закрытым (c:1) и счётчики открыты" '"c":1.*"r":\[' "$(GET content/newsC "id=$P1")"
    expect "likesT после закрытия: голоса удалены (нет n$P1)" '^ok$' "$([[ "$(GET likesT)" != *"\"n$P1\":"* ]] && echo ok || echo bad)"
    expect "stop P2 -> счётчики" '^\[[0-9]+,[0-9]+,[0-9]+\]$' "$(POST send/polls/stop "newsId=$P2")"
    expect "stop: новость без опроса -> -6" '^-6$' "$(POST send/polls/stop "newsId=$N0")"
    expect "stop: newsId=abc -> -7" '^-7$' "$(POST send/polls/stop newsId=abc)"
  fi
else
  echo "SKIP: нужны WRITES=1 и OJHUB_GDPS (id проекта, которым владеет юзер) - новости и опросы не тестируются"
fi

# ---------- нагрузка: чтение + запись одновременно ----------
section "НАГРУЗКА (параллельно)"
mixed() { local i="$1"; S "channel=$(( i % 4 ))" "method=$(( i % 4 ))" "page=$(( i % 3 ))" "name=$(( i % 2 ))"; }
echo "--- $PAR параллельных поисков (разные каналы/сортировки/страницы), только чтение ---"
as_guest
for i in $(seq 1 "$PAR"); do ( cls "$(mixed "$i")" > "$T/par_$i" ) & done; wait
cat "$T"/par_* | sort | uniq -c | sort -rn | head -6; rm -f "$T"/par_*
as_user
echo "--- $PAR параллельных likesT ---"
par "$PAR" GET likesT
if (( CANWRITE )) && [[ -n "$G" ]]; then
  echo "--- чтение (likesT, поиск) одновременно с 20 записями (like-toggle) ---"
  st0=$(like_state p "$G")
  for i in $(seq 1 "$PAR"); do ( cls "$(GET likesT)" > "$T/par_r$i" ) & done
  for i in $(seq 1 20); do ( cls "$(POST send/like "ide=$G" type=0)" > "$T/par_w$i" ) & done
  wait
  echo "чтение:"; cat "$T"/par_r* | sort | uniq -c | sort -rn | head -4
  echo "запись:"; cat "$T"/par_w* | sort | uniq -c | sort -rn | head -4
  rm -f "$T"/par_*
  [[ "$(like_state p "$G")" != "$st0" ]] && { [[ "$(like_state p "$G")" != none ]] && POST send/like "ide=$G" type=0 >/dev/null
    case "$st0" in like) POST send/like "ide=$G" type=0 >/dev/null ;; disl) POST send/dislike "ide=$G" type=0 >/dev/null ;; esac; }
fi
fi # HAVE_AUTH

section "ИТОГО"
nleaks=$(wc -l < "$T/leaks" | tr -d ' ')
nerr=$(wc -l < "$T/errtxt" | tr -d ' ')
echo "ИТОГО: PASS=$pass FAIL=$fail LEAKS=$nleaks ERRTXT=$nerr"
echo "LEAKS - паники, пути, ошибки SQL-движка/схемы (!!! LEAK): смотреть обязательно."
echo "ERRTXT - обычный текст Go-ошибок (~~~ ERRTXT): справочно, важен код ответа, а не текст."
echo "Смотри лог сервера: panic, 500, 'database is locked'. Сравнение двух БД: grep -E '^(PASS|FAIL|RES)' и diff."
