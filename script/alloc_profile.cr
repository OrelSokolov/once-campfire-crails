# Профиль аллокаций горячих путей бенчмарка через allocations_tracer.cr
# (Boehm GC hook; macOS only — на plain Linux шард компилируется в ничто).
#
#   crystal build script/alloc_profile.cr -o tmp/alloc_profile --release
#   ITER=200 ./tmp/alloc_profile 2>tmp/alloc.log        # iter run
#   ITER=0   ./tmp/alloc_profile 2>tmp/alloc_boot.log   # boot baseline
#   ruby lib/allocations_tracer/resolve.rb --top 40 tmp/alloc.log tmp/alloc_profile
#
# Лог пишется с самой первой аллокации (boot/framework), поэтому для
# «чистых» цифр на операцию сравниваются таблицы двух прогонов:
# per-op ≈ (count_iter − count_boot) / ITER.
require "allocations_tracer"

require "bcrypt"
require "../src/app_boot_models"
# порядок хелперов — как в src/app.cr (14–45), чтобы include-ы разрешились
require "../app/helpers/html_sanitizer"
require "../app/helpers/rich_text_helper"
require "../app/helpers/drop_target_helper"
require "../app/helpers/chat_layout"
require "../app/helpers/boosts_erb"
require "../app/helpers/messages_erb"
require "../app/helpers/chat_erb"
require "../app/helpers/emoji_helper"
require "../app/helpers/translations_helper"
require "../app/helpers/avatar_cache"
require "../app/helpers/identity_cache"
require "../app/helpers/cable_bus"
require "../app/helpers/write_queue"
require "../app/helpers/application_helper"
require "../app/helpers/cable_helper"
require "../app/helpers/accounts_helper"
require "../app/helpers/clipboard_helper"
require "../app/helpers/custom_styles_helpers"
require "../app/helpers/boosts_helpers"
require "../app/helpers/bots_helpers"
require "../app/helpers/messages_helper"
require "../app/helpers/users/profiles_helper"
require "../app/helpers/push_subscriptions_helpers"
require "../app/helpers/rooms_helper"
require "../app/helpers/searches_helper"
require "../app/helpers/sessions_helpers"
require "../app/helpers/users/sidebar_helper"
require "../app/helpers/users/avatars_helper"
require "../app/helpers/users_helper"
require "../app/helpers/qr_code_helper"
require "../app/helpers/version_helper"
require "../app/helpers/welcome_helpers"
require "../app/models/application_platform"
require "../app/models/fragment_cache"

CRails.application.initialize!
require "../config/cable"
require "../config/routes"

ITER = ENV.fetch("ITER", "100").to_i
ORIGIN = "http://127.0.0.1:1"
UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36"

# ————— seed (однократно: пустая development-база) —————
def seed!
  return unless ActiveRecord::Base.connection
      .query_one("SELECT COUNT(*) FROM messages", as: Int64) == 0
  now = Time.utc

  account = Account.new(name: "37signals", join_code: "devjoin")
  account.save!

  david = User.new(name: "David Heinemeier Hansson", role: 1,
    email_address: "david@37signals.com",
    password_digest: BCrypt::Password.create("secret", cost: 4).to_s)
  david.save!
  jenga = User.new(name: "Jenga Dubs", email_address: "jenga@37signals.com",
    password_digest: BCrypt::Password.create("secret", cost: 4).to_s)
  jenga.save!
  ryan = User.new(name: "Ryan Shannon", email_address: "ryan@37signals.com",
    password_digest: BCrypt::Password.create("secret", cost: 4).to_s)
  ryan.save!

  room = Rooms::Open.new(name: "Design", creator_id: david.id!)
  room.save!
  # membership'ы не создаём вручную: Rooms::Open#grant_access_to_all_users
  # (after_save_commit) уже выдал их всем активным юзерам.

  # 45 сообщений в смешанных форматах (текст/ссылки/код/цитаты/эмодзи),
  # created_at с шагом 1с — как в контракте «последние 40 по возрастанию».
  bodies = [
    %(<div>Plain check-in from the benchmark seed.</div>),
    %(<div>Look at the <a href="https://37signals.com">deployment notes</a> for production.</div>),
    %(<div>ChatLayout hot path profile</div><pre>SELECT * FROM messages\nORDER BY created_at</pre>),
    %(<h1>Header</h1><div>trix-style body with <strong>bold</strong> and <em>italic</em></div>),
    %(<div>🔥</div>),
    %(<blockquote>Quoting the previous allocation report:<div>allocator is hot</div></blockquote>),
    %(<div>Search terms: deployment production benchmark allocations render</div>),
  ]
  conn = ActiveRecord::Base.connection
  45.times do |i|
    creator = [david, jenga, ryan][i % 3]
    m = Message.new(room_id: room.id!, creator_id: creator.id!,
      client_message_id: "seed-#{i}")
    m.created_at = now - (45 - i).seconds
    m.body = bodies[i % bodies.size]
    m.save!
    Message::Searchable.insert_in_index(conn, m.id!, m.body.to_s.gsub(/<[^>]*>/, " "))
  end
end

seed!

david = User.where("email_address = ?", "david@37signals.com").first?.not_nil!
uid = david.id.not_nil!
room = Room.order("id").first?.not_nil!
rid = room.id.not_nil!
creator = david

Current.user = david
epoch = PageCache.epoch

def bench(label, n, &)
  yield # warm-up (кэши фрагментов, пейджинг и т.д.)
  t = Time.monotonic
  n.times { yield }
  el = Time.monotonic - t
  printf("%-32s %8.2f µs/op (traced)\n", label, el.total_nanoseconds / 1000.0 / n)
end

# ————— горячие пути бенчмарка —————
# BENCH=<name> прогоняет один путь (каждый — отдельный лог/процесс);
# без BENCH — все подряд (смешанный лог).
def selected?(name : String) : Bool
  ENV["BENCH"]?.nil? || ENV["BENCH"] == name
end

# rooms#show: set_room — комната в scope membership'ов юзера
if selected?("room_scope_find")
  bench("room_scope_find", ITER) do
  Room.where("id IN (SELECT room_id FROM memberships WHERE user_id = ?)", uid)
    .where(id: rid).first
end
end

# rooms#show / messages#page: последние 40 сообщений ASC
if selected?("find_messages")
  bench("find_messages", ITER) do
  Message.where("room_id = ?", rid)
    .order("created_at DESC").limit(40).to_a.reverse
end
end

# rooms#show steady state: messages_html с горячим fragment cache
messages = Message.where("room_id = ?", rid)
  .order("created_at DESC").limit(40).to_a.reverse
if selected?("messages_html")
  bench("messages_html", ITER) do
  ChatLayout.messages_html(messages, epoch, room, ORIGIN)
end
end

# rooms#show первый запрос / инвалидация: полный рендер с Miss-путём
if selected?("messages_html_miss")
  bench("messages_html_miss", ITER) do
  FragmentCache.reset!
  ChatLayout.messages_html(messages, epoch, room, ORIGIN)
end
end

# rooms#show: навигация комнаты + message_area (стрим/пагинатор/composer)
if selected?("chat_nav")
  bench("chat_nav", ITER) do
  ChatLayout.chat_nav(room, ua: UA, origin: ORIGIN)
end
end

if selected?("message_area")
  bench("message_area", ITER) do
  html = ChatLayout.messages_html(messages, epoch, room, ORIGIN)
  ChatLayout.message_area(room, html, base_url: ORIGIN)
end
end

# searches#show: FTS5-запрос + match_terms
if selected?("search")
  bench("search", ITER) do
  Message.where(
    %(id IN (SELECT m.id FROM messages m
             JOIN message_search_index idx ON idx.rowid = m.id
             JOIN memberships mm ON mm.room_id = m.room_id
             WHERE mm.user_id = ? AND message_search_index MATCH ?
             ORDER BY m.id DESC LIMIT 100)),
    uid, Message::Searchable.match_terms("deployment production"))
    .order("id ASC").to_a
end
end
