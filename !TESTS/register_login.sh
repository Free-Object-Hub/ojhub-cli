#!/usr/bin/env bash
# ojhub auth torture test. ТОЛЬКО свой dev-инстанс.
BASE="${BASE:-http://127.0.0.1:80}"
API="$BASE/server/133"
REG="$API/user/register.php"
LOGIN="$API/user/login.php"
LOGOUT="$API/user/logout.php"
CHAL="$API/challenge.php"
ALTCHA="${ALTCHA:-}"        # auto = решать через ./altcha, иначе статичный payload/пусто
UA="ojhub-torture/1.0"
R="$RANDOM$RANDOM"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
LEAK_RE='mysql|SQL syntax|Error 1[0-9]{3}|goroutine|panic|runtime error|\.go:[0-9]+|/home/|/usr/|nil pointer|sql:'

alt() { if [[ "$ALTCHA" == auto ]]; then ./altcha "$CHAL"; else printf '%s' "$ALTCHA"; fi; }

body() {
  local out; out=$(curl -sS -m 30 -A "$UA" "$@" 2>&1)
  [[ "$out" =~ $LEAK_RE ]] && echo "!!! LEAK: ${out:0:300}" >&2
  printf '%s' "$out"
}
code() { curl -s -o /dev/null -m 30 -A "$UA" -w '%{http_code}' "$@"; }

# Значения передаются как name=value ИЛИ name@file (для больших)
reg() { # user pass email [extra]
  local u="$1" p="$2" e="$3"; shift 3
  body -X POST "$REG" --data-urlencode "altcha=$(alt)" --data-urlencode "$u" \
    --data-urlencode "$p" --data-urlencode "$e" \
    --data-urlencode "device=t" --data-urlencode "deviceDynamic=t" "$@"
}
login() { # user pass [extra]
  local u="$1" p="$2"; shift 2
  body -X POST "$LOGIN" --data-urlencode "altcha=$(alt)" --data-urlencode "$u" \
    --data-urlencode "$p" --data-urlencode "device=t" --data-urlencode "deviceDynamic=t" "$@"
}
# короткие обёртки: ru=username, pw=password, em=email
ru() { printf 'username=%s' "$1"; }
pw() { printf 'password=%s' "$1"; }
em() { printf 'email=%s' "$1"; }
big() { # big NAME BYTES -> путь к файлу вида NAME@file
  head -c "$2" /dev/zero | tr '\0' 'A' > "$T/$1"; printf '%s@%s' "$1" "$T/$1"; }

expect() { # name regex actual   (пустой ответ = FAIL, если regex явно не содержит ^$)
  if [[ "$3" =~ $2 ]]; then echo "PASS  $1"; pass=$((pass+1))
  else echo "FAIL  $1  => [${3:0:160}]"; fail=$((fail+1)); fi
}
section() { echo; echo "=== $* ==="; }
OK='^\{|^\['

# ---------- preflight ----------
section "PREFLIGHT"
echo "challenge: $(body "$CHAL" | head -c 200)"
[[ "$ALTCHA" == auto && ! -x ./altcha ]] && { echo "нет ./altcha: go build -o altcha altcha.go"; exit 1; }
U="victim_$R"; P='Str0ng!Pass#123'; E="victim_$R@example.com"
out=$(reg "$(ru "$U")" "$(pw "$P")" "$(em "$E")"); echo "base reg: ${out:0:150}"
out=$(login "$(ru "$U")" "$(pw "$P")")
if [[ ! "$out" =~ $OK ]]; then
  echo "ПРЕФЛАЙТ ПРОВАЛЕН: базовый логин не вернул JSON: [$out]"
  echo "проверь BASE/пути/altcha (ALTCHA=auto или dev-флаг) и вручную: curl -v -X POST $LOGIN -d 'username=x&password=y'"
  exit 1
fi
echo "OK, база живая"

# ---------- 1. методы / формат ----------
section "МЕТОДЫ / ФОРМАТ"
for m in GET PUT DELETE PATCH; do
  expect "register $m отбит" '^(405|200|307)$' "$(code -X $m "$REG")"
  expect "login $m отбит"    '^(405|200|307)$' "$(code -X $m "$LOGIN")"
done
echo "(GET отдаёт 307 редирект — смотри, куда и зачем: $(curl -s -o /dev/null -w '%{redirect_url}' "$LOGIN"))"
expect "JSON вместо form -> отказ" '^-[0-9]$|rror' \
  "$(body -X POST "$REG" -H 'Content-Type: application/json' -d "{\"username\":\"j$R\",\"password\":\"x\",\"email\":\"j$R@e.com\"}")"
expect "пустое тело register" '^-[0-9]$|rror' "$(body -X POST "$REG")"
expect "пустое тело login"    '^-[0-9]$|rror' "$(body -X POST "$LOGIN")"
expect "креды в query логина" '^-[0-9]$' "$(body -X POST "$LOGIN?username=$U&password=$P&altcha=$(alt)")"
expect "pollution username=a&username=b" "$OK|^-[0-9]$" \
  "$(body -X POST "$LOGIN" --data-urlencode "altcha=$(alt)" -d "username=nobody&username=$U" --data-urlencode "password=$P")"
expect "username[]=x" '^-[0-9]$|rror' "$(body -X POST "$LOGIN" --data-urlencode "altcha=$(alt)" -d "username[]=$U" --data-urlencode "password=$P")"

# ---------- 2. ALTCHA ----------
section "ALTCHA"
expect "login без altcha"      '^-3$' "$(body -X POST "$LOGIN" --data-urlencode "username=$U" --data-urlencode "password=$P")"
expect "register без altcha"   '^-2$' "$(body -X POST "$REG" --data-urlencode "username=z$R" --data-urlencode "password=$P" --data-urlencode "email=z$R@e.com")"
expect "login мусорный altcha" '^-3$' "$(body -X POST "$LOGIN" -d "altcha=AAAA" --data-urlencode "username=$U" --data-urlencode "password=$P")"
expect "login altcha=null"     '^-3$' "$(body -X POST "$LOGIN" -d "altcha=null" --data-urlencode "username=$U" --data-urlencode "password=$P")"
expect "login altcha 2MB"      '^-3$' "$(body -X POST "$LOGIN" --data-urlencode "$(big altcha 2000000)" --data-urlencode "username=$U" --data-urlencode "password=$P")"
if [[ -n "$ALTCHA" ]]; then
  A1="$(alt)"
  body -X POST "$LOGIN" --data-urlencode "altcha=$A1" --data-urlencode "username=$U" --data-urlencode "password=$P" >/dev/null
  expect "РЕПЛЕЙ того же altcha отбит" '^-3$' \
    "$(body -X POST "$LOGIN" --data-urlencode "altcha=$A1" --data-urlencode "username=$U" --data-urlencode "password=$P")"
fi

# ---------- 3. валидация register ----------
section "ВАЛИДАЦИЯ REGISTER"
expect "пустой username"      '^-4$' "$(reg "$(ru '')" "$(pw "$P")" "$(em "a$R@e.com")")"
expect "пустой password"      '^-4$' "$(reg "$(ru "a$R")" "$(pw '')" "$(em "a$R@e.com")")"
expect "всё пустое"           '^-4$' "$(reg "$(ru '')" "$(pw '')" "$(em '')")"
expect "пустой email"         '^-4$' "$(reg "$(ru "b$R")" "$(pw "$P")" "$(em '')")"
expect "username из пробелов" '^-4$' "$(reg "$(ru '     ')" "$(pw "$P")" "$(em "c$R@e.com")")"
expect "username табы/\\n"    '^-4$' "$(reg "$(ru $'\t\n')" "$(pw "$P")" "$(em "d$R@e.com")")"
for bad in 'notanemail' '@' 'a@' '@b.com' 'a@b' 'a b@c.com' 'a@b..com' 'a@@b.com' '<script>@x.com' \
           $'a@b.com\r\nBcc: evil@x.com' 'a@b.com%0d%0aBcc:x@y.com' "$(printf 'a%.0s' {1..300})@example.com" \
           'a@[127.0.0.1]' '"a b"@c.com' 'a@b.c'; do
  expect "bad email: ${bad:0:40}" '^-4$' "$(reg "$(ru "e$RANDOM$R")" "$(pw "$P")" "$(em "$bad")")"
done
for pl in "' OR '1'='1" "admin'--" "x'; DROP TABLE users;--" '" OR ""="' "' UNION SELECT 1,2,3--" \
          '<script>alert(1)</script>' '<img src=x onerror=alert(1)>' '../../../etc/passwd' \
          '${jndi:ldap://x/a}' '{{7*7}}' '%00' $'a\r\nSet-Cookie: x=1' $'a\u200bb' '🔥🔥🔥' 'ＡＤＭＩＮ'; do
  out=$(reg "$(ru "$pl")" "$(pw "$P")" "$(em "inj$RANDOM$R@e.com")")
  echo "inj [$pl] => ${out:0:90}"
done
expect "username 10000 символов" '^-4$|rror' "$(reg "$(big username 10000)" "$(pw "$P")" "$(em "long$R@e.com")")"
expect "username 1MB"            '^-4$|rror' "$(reg "$(big username 1000000)" "$(pw "$P")" "$(em "long2$R@e.com")")"
expect "password '1'"            '^-4$' "$(reg "$(ru "w1$R")" "$(pw 1)" "$(em "w1$R@e.com")")"
expect "password = username"     '^-4$' "$(reg "$(ru "same$R")" "$(pw "same$R")" "$(em "same$R@e.com")")"
expect "password 'password'"     '^-4$' "$(reg "$(ru "w2$R")" "$(pw password)" "$(em "w2$R@e.com")")"
echo "[ИНФО] FAIL на слабые пароли = нет политики паролей в коде. Решай сам, нужна ли."

# ---------- 4. DoS / большие тела ----------
section "DoS"
t0=$(date +%s.%N)
out=$(login "$(ru "$U")" "$(big password 1000000)")
t1=$(date +%s.%N)
echo "логин с паролем 1MB: [${out:0:40}] за $(echo "$t1 - $t0" | bc)s"
out=$(login "$(ru "$U")" "$(big password 11000000)")
echo "логин с телом 11MB (ждём отказ): [${out:0:100}]"
echo "slow body (20с):"
body -m 20 -X POST "$LOGIN" --limit-rate 10 -d "username=$U&password=$(head -c 2000 /dev/zero | tr '\0' A)" | head -c 100; echo

# ---------- 5. bcrypt ----------
section "ХЭШИРОВАНИЕ"
LONGA="$(head -c 72 /dev/zero | tr '\0' A)"
reg "$(ru "trunc$R")" "$(pw "${LONGA}X")" "$(em "trunc$R@e.com")" >/dev/null
expect "пароль, отличающийся после 72 байт, НЕ логинит" '^-1$' "$(login "$(ru "trunc$R")" "$(pw "${LONGA}Y")")"
expect "регистр пароля важен"    '^-1$' "$(login "$(ru "$U")" "$(pw "${P^^}")")"
expect "пароль + пробел"         '^-1$' "$(login "$(ru "$U")" "$(pw "$P ")")"

# ---------- 6. дубликаты ----------
section "ДУБЛИКАТЫ"
D="dup$R"
reg "$(ru "$D")" "$(pw "$P")" "$(em "$D@e.com")" >/dev/null
expect "тот же username+email"      '^-4$' "$(reg "$(ru "$D")" "$(pw "$P")" "$(em "$D@e.com")")"
expect "тот же username, др. email" '^-4$' "$(reg "$(ru "$D")" "$(pw "$P")" "$(em "other$D@e.com")")"
expect "тот же email, др. username" '^-4$' "$(reg "$(ru "x$D")" "$(pw "$P")" "$(em "$D@e.com")")"
expect "username другим регистром"  '^-4$' "$(reg "$(ru "${D^^}")" "$(pw "$P")" "$(em "u1$D@e.com")")"
expect "email другим регистром"     '^-4$' "$(reg "$(ru "u2$D")" "$(pw "$P")" "$(em "${D^^}@E.COM")")"
expect "username + пробел"          '^-4$' "$(reg "$(ru "$D ")" "$(pw "$P")" "$(em "u3$D@e.com")")"
expect "username с \\u200b"         '^-4$' "$(reg "$(ru "${D:0:3}"$'\u200b'"${D:3}")" "$(pw "$P")" "$(em "u4$D@e.com")")"
echo "гомоглиф (кириллическая а): $(reg "$(ru "${D/d/а}")" "$(pw "$P")" "$(em "u6$D@e.com")" | head -c 80)"
expect "username == чужой email"    '^-4$' "$(reg "$(ru "$D@e.com")" "$(pw "$P")" "$(em "u7$D@e.com")")"
expect "email == чужой username"    '^-4$' "$(reg "$(ru "u8$D")" "$(pw "$P")" "$(em "$D")")"

# ---------- 7. гонка ----------
section "RACE"
RN="race$R"
for i in $(seq 1 50); do ( reg "$(ru "$RN")" "$(pw "$P")" "$(em "$RN@e.com")" > "$T/race_$i" ) & done
wait
ok=$(grep -lE "$OK" "$T"/race_* 2>/dev/null | wc -l)
echo "успешных регистраций одного username из 50 параллельных: $ok (должно быть 1)"
cat "$T"/race_* | cut -c1-40 | sort | uniq -c | sort -rn | head -5
echo "в БД: SELECT COUNT(*) FROM users WHERE username='$RN';"

# ---------- 8. логин ----------
section "ЛОГИН"
expect "несуществующий юзер -> -2" '^-2$' "$(login "$(ru "nobody_$R")" "$(pw "$P")")"
expect "неверный пароль -> -1"     '^-1$' "$(login "$(ru "$U")" "$(pw wrong)")"
echo "[ИНФО] -2 vs -1 = перечисление пользователей."
expect "пустые поля"      '^-[0-9]$|rror' "$(login "$(ru '')" "$(pw '')")"
expect "логин по email"   "$OK" "$(login "$(ru "$E")" "$(pw "$P")")"
expect "email в др. регистре" "$OK|^-2$" "$(login "$(ru "${E^^}")" "$(pw "$P")")"
for pl in "' OR '1'='1" "' OR 1=1-- -" "admin'-- " "\" OR \"1\"=\"1" "') OR ('1'='1" "' OR 1=1#" "x' AND SLEEP(5)-- -"; do
  t0=$(date +%s.%N); out=$(login "$(ru "$pl")" "$(pw "$pl")"); t1=$(date +%s.%N)
  [[ "$out" =~ $OK ]] && echo "!!! SQLi ПРОШЁЛ: $pl"
  echo "sqli [$pl] => ${out:0:30} ($(echo "$t1 - $t0" | bc)s; ~5с на SLEEP = инъекция работает)"
done

section "ТАЙМИНГ"
avg() { local s=0 t; for i in $(seq 1 15); do
  t=$(curl -s -o /dev/null -w '%{time_total}' -X POST "$LOGIN" --data-urlencode "altcha=$(alt)" --data-urlencode "username=$1" -d "password=wrong"); s=$(echo "$s + $t" | bc); done
  echo "scale=4; $s / 15" | bc; }
echo "существующий: $(avg "$U")s   несуществующий: $(avg "nobody_$R")s  (разница = утечка)"

section "БРУТФОРС / RATE LIMIT"
for i in $(seq 1 100); do login "$(ru "$U")" "$(pw "wrong$i")" | head -c 20; echo; done | sort | uniq -c
expect "после 100 неверных верный пароль (блок или нет — смотри глазами)" '.' "$(login "$(ru "$U")" "$(pw "$P")" | head -c 60)"
echo "200 параллельных:"
for i in $(seq 1 200); do ( login "$(ru "$U")" "$(pw wrong)" | head -c 20; echo ) & done | sort | uniq -c
wait
echo "все -1 без задержек/429 = rate limit нет."

# ---------- 9. утечки ----------
section "УТЕЧКИ"
out=$(login "$(ru "$U")" "$(pw "$P")")
for needle in '\$2[aby]\$' '\$argon2' '"[Pp]assword"' 'pass(word)?_?hash'; do
  [[ "$out" =~ $needle ]] && echo "!!! в ответе логина: $needle"
done
echo "ответ логина:"; echo "$out" | head -c 800; echo
echo "токены (длина/паттерн):"
for i in 1 2 3 4 5 6; do reg "$(ru "tok$i$R")" "$(pw "$P")" "$(em "tok$i$R@e.com")" | grep -oE '"[Tt]oken"\s*:\s*"[^"]+"'; done

# ---------- 10. заголовки ----------
section "ЗАГОЛОВКИ"
for h in 'X-Forwarded-For: 1.2.3.4' "X-Forwarded-For: 1.1.1.1' OR '1'='1" 'X-Forwarded-For: ZZZZ,,,;;;' 'X-Real-IP: 127.0.0.1'; do
  expect "[$h]" "$OK|^-[0-9]$" "$(login "$(ru "$U")" "$(pw "$P")" -H "$h")"
done
echo "UA 100KB:"; login "$(ru "$U")" "$(pw "$P")" -A "$(head -c 100000 /dev/zero | tr '\0' U)" | head -c 120; echo
echo "UA с кавычками:"; login "$(ru "$U")" "$(pw "$P")" -A "Mozilla' OR '1'='1\"; DROP--" | head -c 120; echo
echo "device 1MB + инъекция:"
body -X POST "$LOGIN" --data-urlencode "altcha=$(alt)" --data-urlencode "username=$U" --data-urlencode "password=$P" \
  --data-urlencode "$(big device 1000000)" --data-urlencode "deviceDynamic=x'--" | head -c 150; echo
echo "засорение devices: 200 логинов с разным device"
for i in $(seq 1 200); do login "$(ru "$U")" "$(pw "$P")" --data-urlencode "device=dev$i" >/dev/null & done; wait
echo "-> проверь в БД число устройств у $U, лимит есть?"
echo "CORS:"; curl -sI -X POST "$LOGIN" -H 'Origin: https://evil.example' | grep -i access-control

# ---------- 11. логаут ----------
section "ЛОГАУТ"
echo "(токен передаётся как в RequireDeviceForInactiveAccs; поправь под себя)"
expect "без токена"   '^$|[Dd]enied|^-[0-9]$|rror' "$(body -X POST "$LOGOUT")"
expect "токен-мусор"  '^$|[Dd]enied|^-[0-9]$|rror' "$(body -X POST "$LOGOUT" -d token=garbage)"
expect "токен SQLi"   '^$|[Dd]enied|^-[0-9]$|rror' "$(body -X POST "$LOGOUT" --data-urlencode "token=' OR '1'='1")"

echo; echo "ИТОГО: PASS=$pass FAIL=$fail"
echo "Смотри лог сервера: panic, 500, рост памяти/горутин."
