# Профиль аллокаций горячих путей бенчмарка (allocations_tracer.cr)

Замерено локально на macOS (M-серия, release-сборка, Crystal 1.22 dev) через
`OrelSokolov/allocations_tracer.cr` — hook на `GC.malloc/malloc_atomic/realloc`
(Boehm). На plain Linux (docker-образ бенчмарка) шард компилируется в ничто,
так что аллокации смотрим только с dev-машины; сами числа release-сборки.

## Как воспроизвести

```sh
# 1) dev-зависимость уже в shard.yml; собрать и поднять локальную базу:
crystal run bin/crails -- db:migrate          # db/development.sqlite3

# 2) собрать профилировщик (сид насыпается сам при пустой базе):
crystal build script/alloc_profile.cr -o tmp/alloc_profile --release \
  --link-flags="-undefined dynamic_lookup"

# 3) прогоны (каждый путь — свой лог; BENCH=none ITER=0 — boot-базлайн):
BENCH=none ITER=0 ./tmp/alloc_profile 2>tmp/alloc_boot.log
BENCH=messages_html ITER=15 ./tmp/alloc_profile 2>tmp/alloc_messages_html.log
ruby lib/allocations_tracer/resolve.rb tmp/alloc_messages_html.log tmp/alloc_profile

# честные тайминги без трейсера — собрать tmp/notrace.cr (sed-вырезанный require)
```

Локальные патчи `lib/` (gitignored, только для этой машины): image_processing_cr
не линкует libvips на darwin (`-l:libvips.so.42` — Linux-only директива ld) и
не зовёт vips-FFI в init/проверках версий; vips-операции в профиле не нужны.

## Цифры (boot 10 727 аллокаций / 1.04 MB вычтен; 15 итераций + warmup)

| путь | µs/op | аллокаций/op | байт/op |
|---|---:|---:|---:|
| room_scope_find (set_room) | 27.9 | 191 | 12 KB |
| find_messages (последние 40) | 109.3 | 694 | 70 KB |
| messages_html, fragment cache HIT | 111.5 | 2 889 | 1.76 MB |
| messages_html, cache MISS (полный рендер) | 2 362.8 | 38 737 | 7.13 MB |
| chat_nav | 25.6 | 1 407 | 84 KB |
| message_area (+ messages_html hit) | 185.6 | 3 060 | 2.60 MB |
| search (FTS5, 13 хитов) | 29.4 | 317 | 30 KB |

## Кто аллоцирует (по таблицам resolve.rb)

1. **`String::Builder` без предразмера — главный источник байтов.**
   `ChatLayout.messages_to` / `message_area` растят буфер удвоениями от
   малого до ~512 KB: ~975 KB realloc-чёрна на один cache-hit рендер
   (realloc в Boehm = новая аллокация + копия), плюс `to_s` копирует итог
   ~327 KB. За miss-рендер — ~5.2 MB только на рост буфера. Лечится
   `String.build(capacity: …)` (эвристика ~8 KB × messages.size или
   memo-размер прошлой страницы).

2. **Фиксированный 8 KB `IO::Memory` на каждый партиал сообщения.**
   `MessagesERB#__erb_render_partial` заводит IO::Memory(8 192) и на
   ~1 KB контента: IO::Memory growth 9 830+8 192, `String::new` 8 179 и
   два `String#+` ~8 170 — ~40 KB мусора на сообщение (×40 = 1.6 MB за
   miss-рендер). Лечится предразмером под средний размер сообщения или
   записью напрямую в родительский builder.

3. **AR `__read_row`: typed-Hash на строку.** 40 строк → 694 аллокации:
   на строку `Hash#dup` 384 B + `Hash#resize` 384 B + `[]=` 192 B +
   объект Message 192 B + строки колонок. Хеш дублируется и ресайзится —
   кандидат на построение записи без промежуточного Hash (или на
   переиспользование буфера).

4. **Пересборка страницы на cache-hit.** Steady-state `messages_html`
   (2 889 аллокаций / 1.76 MB на запрос) — конкатенация 40 фрагментов
   из fragment cache в новую строку каждый раз. PageCache (rooms#show)
   кеширует итоговую страницу, но после каждого post_message (epoch
   инвалидируется) следующий room_show платит полный miss-путь:
   ~38.7 K аллокаций / 7.1 MB — в смешанном режиме бенчмарка это и есть
   основной аллокационный поток.

5. Мелочи: `Array(Char|String)` по 8 шт/сообщение из split-хелперов
   (`all_emoji?` / `message_sound`); `chat_nav` — User-запрос + имена
   (1 407 аллокаций) на каждый рендер навигации.

## Контекст бенчмарка

- Чистые GET-роуты в steady state уходят в PageCache (ETag/304) — их
  аллокационный след мал; всё выше — цена рендера после инвалидации.
- post_message (mixed) инвалидирует epoch → miss-рендер room_show на
  каждый следующий запрос: пункт 1+2 дают ~85% байтов этого пути.
- find_messages/search — AR-слой (пункт 3): дёшево по времени, но
  694 аллокации/40 строк кормят GC.

## Оптимизации (2026-12-10) и их эффект

Применялись пункты 1+2 (предсказанные планом), пункт 3 (кэш готовых
байтов) не делался. Байт-паритет проверен: DOM 40 сообщений
sha256 `bdc47083…` совпадает до/после всех правок (tmp/size_check2).

**Пункт 2 — предразмеры `String.build`** (`chat_layout.cr`):
`messages_html` — `capacity: messages.size * 8192` (измеренный DOM
≈8.2 KB/сообщение), `message_area` — `html.bytesize + 4096`,
`chat_nav` — 8 192. Цепочка удвоений буфера исчезла: hit-рендер
1.76 → 1.05 MB/op.

**Пункт 1a — пул скретч-буферов в erb_cr** (`lib/erb_cr/src/rendering.cr`,
LOCAL PATCH, gitignored — см. ниже): каждый партиал/capture свапил
свежий `IO::Memory` и растил его от 64 байт; теперь acquire/release
из общего пула (module class var + Atomic::Flag, POOL_CAP=8), буфер
после `clear` сохраняет ёмкость. Пул обязан быть глобальным: инстанс
рендер-контекста создаётся на каждое сообщение, per-instance free-list
не переиспользовал ничего (вложенные партиалы держат буферы одновременно).

**Пункт 1b — блочные хелперы пишут в буфер напрямую**
(`messages_erb.cr`): `message_tag`/`message_presentation` возвращали
`String#+`-конкатенации (~3 × 8 KB копий на сообщение); теперь
`__erb_out` в текущий буфер (семантика Rails block helpers), call sites
в шаблонах — `<%= … %>` (проверено: других call sites нет).

Итог per-op (boot вычтен; 15 итераций / miss — 5):

| путь | аллокаций до→после | байт до→после |
|---|---|---|
| messages_html (cache hit) | 2 889 → 2 770 | 1.76 MB → 0.89 MB (**−49%**) |
| messages_html (cache miss) | 38 737 → 36 855 | 7.13 MB → 3.77 MB (**−47%**) |
| message_area | 3 060 → 2 930 | 2.60 MB → 1.56 MB (**−40%**) |
| chat_nav | 1 407 → 1 383 | 84 KB → 72 KB (−14%) |
| room_scope/find/search | без изменений | без изменений |

Тайминги (без трейсера, зашумлены ±20–30% на этой машине): miss
2.36 → 2.27 ms/op, message_area 185 → 169 µs. Аллокационные счётчики —
детерминированные, им и верить.

Остаток miss-пути (3.77 MB): `to_s`-копия результата партиала
(~8 KB/сообщение, инвариант API SafeString), пайплайн
`text_presentation` (sanitize/autolink — цепочка gsub-копий) и
AR `__read_row` Hash-и (пункт 3 из «кто аллоцирует»).

### ВАЖНО: локальные патчи шардов

- `lib/erb_cr/src/rendering.cr` — пул буферов. **Не в git** (lib/
  gitignored): следующий `shards install` сотрёт. По AGENTS.md-флоу
  патч нужно перенести в шард-репозиторий erb_cr (bump версии), затем
  подтянуть версию здесь и перетестировать. Не сделано — требует
  публикации на GitHub (подтверждение владельца).
- `lib/image_processing_cr` — на darwin libvips линкуется через
  `@[Link("vips")]` (brew, pkg-config) вместо Linux-only директивы
  `-l:libvips.so.42`; init!/version живые. Тоже gitignored — кандидат
  в шард (см. AGENTS.md-флоу).
- `lib/active_support_cr/src/process_shared.cr` — darwin-ветка: без
  robust-мьютексов (в macOS SDK нет `pthread_mutexattr_setrobust`/
  `pthread_mutex_consistent`) и `MAP_ANON=0x1000` (Linux 0x20).
  Кандидат в шард.
- `lib/active_support_cr/src/core_ext.cr` — фикс `Object#in?(String)`:
  `self.as(String)` не компилировался для Char (Crystal 1.22 stdlib зовёт
  `Char#in?(String)` из crypto/bcrypt). Кандидат в шард.
