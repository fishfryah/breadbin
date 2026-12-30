\ Breadbin Forth calendar
\ Usage:
\   2026 12 print-month
\   2026 print-year

: leap? ( y -- flag )
  dup 4 mod 0=
  over 100 mod 0= 0= or
  over 400 mod 0= or
  and ;

: month-days ( month year -- days )
  over 2 = if
    nip leap? if 29 else 28 then exit
  then
  drop
  dup 1 = if drop 31 exit then
  dup 3 = if drop 31 exit then
  dup 4 = if drop 30 exit then
  dup 5 = if drop 31 exit then
  dup 6 = if drop 30 exit then
  dup 7 = if drop 31 exit then
  dup 8 = if drop 31 exit then
  dup 9 = if drop 30 exit then
  dup 10 = if drop 31 exit then
  dup 11 = if drop 30 exit then
  dup 12 = if drop 31 exit then
  drop 0 ;

: month-name ( n -- )
  dup 1 = if drop ." January" exit then
  dup 2 = if drop ." February" exit then
  dup 3 = if drop ." March" exit then
  dup 4 = if drop ." April" exit then
  dup 5 = if drop ." May" exit then
  dup 6 = if drop ." June" exit then
  dup 7 = if drop ." July" exit then
  dup 8 = if drop ." August" exit then
  dup 9 = if drop ." September" exit then
  dup 10 = if drop ." October" exit then
  dup 11 = if drop ." November" exit then
  dup 12 = if drop ." December" exit then
  drop ." ???" ;

\ 0 = Sunday ... 6 = Saturday
: zeller-dow ( day month year -- dow )
  over 3 < if
    1- swap 12 + swap
  then
  \ day month year
  dup 100 mod >r          \ K on return stack
  100 / >r                \ J on return stack  (stack now: day month)
  1+ 13 * 5 /             \ floor(13*(m+1)/5)
  +                       \ + day
  r>                      \ K
  dup 4 / +               \ + K + K/4
  r>                      \ J
  dup 4 / +               \ + J/4
  2 * -                   \ - 2*J
  7 mod
  1- 7 mod ;

: .day ( n -- )
  dup 10 < if space then
  . ;

: print-leading ( dow -- )
  begin
    dup 0> while
      ."    "
      1-
  repeat
  drop ;

: print-month ( year month -- )
  2dup month-name space . cr
  ." Su Mo Tu We Th Fr Sa" cr
  1 over over zeller-dow dup >r
  print-leading
  over over month-days 1+ 1 do
    i .day
    r@ i + 7 mod 0= if cr then
  loop
  r> drop
  cr cr ;

: print-year ( year -- )
  13 1 do
    dup i print-month
  loop drop ;

: ask-number  ." :" pad 20 accept pad swap number? 0= if drop 0 then ;

." Provide Year "
ask-number
." Provide Month "
ask-number
print-month

." Provide Year "
ask-number
print-year

