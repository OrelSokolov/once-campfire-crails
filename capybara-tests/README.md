# capybara-tests — генерация артефактов парити: Rails vs crails

Ruby-харнесс для скриншот-артефактов. Каждая страница открывается в headless
Chrome (cuprite/ferrum), для каждого состояния пишутся два артефакта —
полностраничный PNG и нормализованный HTML — в `artifacts/<target>/`.
Сравнение и отчёт делает гем [twinshot](https://rubygems.org/gems/twinshot)
(см. корневой `twinshot.yml`).

- **rails** — upstream once-campfire (бенчмарк-копия в `../bench-workspace/once-campfire`).
- **crails** — форк в корне репо (`..`).

## Запуск

```bash
TARGET=rails bin/run           # полный прогон, артефакты → artifacts/rails/
TARGET=crails bin/run          # артефакты → artifacts/crails/
```

Полный цикл (генерация обоих таргетов + сравнение) — через twinshot из корня
репо:

```bash
bundle exec twinshot generate oracle   # = TARGET=rails bin/run
bundle exec twinshot generate current  # = TARGET=crails bin/run
bundle exec twinshot compare           # отчёт → twinshot-report/
```

`bin/run` сам поднимает таргет (свежая копия сида, случайный порт, свой
redis/jobs-db для rails), прогоняет сьют и гасит его. Аргументы после
`--target` пробрасываются в minitest:

```bash
TARGET=rails bin/run -n /RoomsTest/          # фильтр по имени теста
TARGET=rails bin/run -n /test_renders_room/  # фильтр по одному тесту
```

Переменные окружения:

| Переменная        | Значение по умолчанию        | Что делает                                                             |
|-------------------|------------------------------|------------------------------------------------------------------------|
| `TARGET`          | `rails`                      | Какой таргет поднимать.                                                |
| `PARITY_ARTIFACTS`| `artifacts/<target>`         | Куда писать артефакты (для второго базлайн-прогона).                   |
| `PARITY_SEED`     | `20260302`                   | Seed minitest: фиксированный порядок тестов ⇒ одинаковая контаминация. |
| `PARITY_KEEP`     | –                            | `=1` — не удалять сид-каталог таргета (`tmp/seed-crails-*`) после прогона. |
| `PARITY_RUBY`     | `command -v ruby`            | Интерпретатор харнесса и oracle-таргета (по умолчанию — ruby из `PATH`). |

Руби — `ruby >= 3.4.5` из `PATH` (asdf/rvm активированный); `PARITY_RUBY`
пинит конкретный интерпретатор (напр. прямой инсталлятор `~/.asdf/installs/ruby/<ver>/bin/ruby`,
миная шимы — чище для дочерних процессов oracle-таргета). `bin/run` сам чистит
`GEM_HOME`/`GEM_PATH` и пр. Под Homebrew-руби (`command -v ruby` → `/opt/homebrew/...`,
4.0.x) бандл оракула не установлен — Rails-сторона падает молча; работает
`PARITY_RUBY=~/.asdf/installs/ruby/3.4.5/bin/ruby`.

Сид: `../bench-workspace/once-campfire-verification/fixtures/default/` —
копируется в свежий каталог на каждый прогон (БД + файлы), внешние endpoint'ы
(push/webhook) карантируются на `127.0.0.1:9`.

## Подготовка окружения (свежая машина)

1. **Сид харнесса** — `ruby bin/seed` в `../bench-workspace/once-campfire-verification/`
   (нужен docker; образ reference собирается при первом запуске).
2. **Oracle** — `rake download[rails]`, затем `bundle install` и
   `SECRET_KEY_BASE_DUMMY=1 ./bin/rails assets:precompile` в
   `../bench-workspace/once-campfire/` (без прекомпиляции — 404 на digest-ассетах).
3. **Ассеты crails** — `public/assets/` должен содержать сборку, дайджесты
   которой совпадают со статическим `app/views/importmap.html` (пин
   дайджестов Rails-оракула). Таковой является прекомпилированная сборка
   самого оракла (шаг 2):
   `cp -r ../bench-workspace/once-campfire/public/assets/. public/assets/`.
   Ассеты из сборки Express (`bin/build-assets.js`) дают другие дайджесты —
   JS-контроллеры не догружаются, сообщения остаются `visibility: hidden`.
4. **Патч оракла** — `harness/oracle-parity.patch`, два хунка:
   - nil-guard на `message.creator` в `message_fragment_cache_key`: с 2026-10-08
     (74381e8) апстрим 500-ит всю страницу комнаты с удалённым автором, вместо
     эталонной заглушки «Failed to load message content»;
   - `rate_limit to: 25` в `SessionsController`: лимит апстрима (10 логинов /
     3 мин на IP) на быстрой машине пробивается сьютом, идущим с одного
     127.0.0.1 (~2 мин на полный прогон).
   Применять `git -C ../bench-workspace/once-campfire apply
   capybara-tests/harness/oracle-parity.patch` на чистом чекауте.
5. **bin/app** — `crystal build src/app.cr -o bin/app --release` из корня
   (без `-Dwithout_mt`: Process.fork удалён из stdlib Crystal 1.22; parity-бут
   идёт на stdlib-транспорте одним процессом).

## Сьют

`tests/01..11_*_test.rb` — minitest + capybara. Порядок фиксирован seed'ом.
72 теста, ~130 артефактов на таргет (PNG+HTML по каждому `snap`).

## Harness

| Файл                  | Роль                                                                                                     |
|-----------------------|----------------------------------------------------------------------------------------------------------|
| `harness/boot.rb`     | Подъём/гашение таргета, копия сида, карантин endpoint'ов, чистое окружение для дочерних процессов.        |
| `harness/states.rb`   | Кэш сессий по ролям: логин один раз, куки ре-валидируются через `GET /users/me/sidebar` (401 ⇒ ре-логин).  |
| `harness/snap.rb`     | `settled_snap`: ожидание «network idle + turbo-frame complete + нет анимаций + двойной rAF», затем PNG и HTML. |
| `harness/normalize.rb`| Нормализация HTML перед записью артефакта (см. ниже); сравнение делает twinshot.                          |

## Детерминизм

Два подряд rails-прогона дают побайтово одинаковые артефакты (0 diff).
Что для этого сделано:

- **Фиксированный seed** — одинаковый порядок тестов и, значит, одинаковая
  межтестовая контаминация БД.
- **`stable_html`** — двойной захват нормализованного HTML до совпадения
  (до 6 попыток): гасит гонки турбо-фреймов и late-обновлений DOM.
- **`settled`** перед скриншотом: все `turbo-frame[src]` complete,
  `getAnimations() == 0`, двойной `requestAnimationFrame`, `document.fonts.ready`,
  все `<img>` загружены.
- **Инжект `quiet`-CSS** (`animation: none`, прозрачный caret) и удаление
  `.flash` перед снимком.
- **Стаб View Transitions**: ferrum-расширение `tmp/no-view-transitions.js`
  подменяет `Document.prototype.startViewTransition` (флагами Chrome отключить
  нельзя; extensions в ferrum — это пути к файлам).
- **`mask_times`**: `time`-элементы скрываются только для PNG (в HTML время
  нормализуется, не выбрасывается).
- **Нормализация HTML** (`harness/normalize.rb`): CSRF-токены, base URL →
  `__BASE__`, порт → `__PORT__`, `?v=` → `__V__`, время/epoch → `__TIME__` /
  `__EPOCH__`, клиентские id → `__CID__`, signed-stream-name, QR base64,
  transfer-токены → `__TOKEN__`, `tabindex="-1"`, turbo busy/complete,
  cable-source connected, whitespace-скраб и сортировка атрибутов вне `<pre>`.

## Известное: сегфолт crails

`bin/app` (crails) падает по segfault (signal 11) где-то в течение
многосессионных live-тестов; поодиночке те же тесты проходят, краш
кумулятивный. Harness это переживает: `before_setup` каждого теста
проверяет сервер (`GET /up`) и при смерти перезапускает его на том же
data-каталоге (БД и файлы сохраняются, куки/сессии валидны). Тест, во время
которого сервер умер, падает и не пишет артефакты (→ `missing` в отчёте
twinshot) — это и есть сигнал краша; остальные тесты прогоняются дальше.

Тесты, падающие на crails до снимка, не пишут артефакты — список таких
«дыр» виден в отчёте twinshot как `missing in target`. **Фикс расхождений
crails — отдельная задача**, сьют и harness целенаправленно не «прощают»
различия: сначала артефакт, потом разбор.
