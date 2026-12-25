# Разовый репродюсер краша воркера джоб (не компилируется в bin/app):
#   crystal run script/destroy_repro.cr
# Воспроизводит Trap из Room::DestroyJob#destroy_one_message_at_a_time
# на чистом сиде, без очереди/HTTP/ActionCable:
#   cp -r <seed>/db /tmp/crails-mini/db && ... (см. docs/segfault-investigation)
require "../src/app_boot_models"

room = Room.find(486777696_i64).not_nil! # labels.rooms.watercooler
puts "room #{room.id} #{room.name.inspect}, messages=#{room.messages.size}"
room.messages.each do |m|
  puts "destroying message #{m.id}..."
  m.destroy
  puts "  destroyed"
end
puts "all messages destroyed, room destroy..."
room.destroy
puts "DONE"
