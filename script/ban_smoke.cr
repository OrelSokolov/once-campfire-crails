# Ban#ip_address_is_public (oracle ban.rb) and RecordNotUnique on SQLite
# (active_record_cr: "UNIQUE constraint failed" must map like "duplicate key"):
#   crystal run script/ban_smoke.cr
require "../src/app_boot_models"

david = User.where("email_address = ?", "david@37signals.com").first!.not_nil!

{"127.0.0.1" => false, "10.0.0.1" => false, "192.168.1.1" => false,
 "169.254.1.1" => false, "::1" => false, "fe80::1" => false, "fc00::1" => false,
 "not-an-ip" => false, "8.8.8.8" => true, "2001:4860:4860::8888" => true}.each do |ip, expect_valid|
  ban = Ban.new(user_id: david.id!, ip_address: ip)
  got = ban.valid?
  mark = got == expect_valid ? "OK  " : "FAIL"
  puts "#{mark} Ban ip=#{ip.ljust(24)} valid=#{got} (expected #{expect_valid}) #{got ? "" : ban.errors.full_messages.join("; ")}"
end

# Nothing above was saved; a duplicate email must raise RecordNotUnique, not
# a raw SQLite3::Exception (JoinsController/FirstRunsController rescue it).
dup = User.new(name: "dup", email_address: david.email_address.to_s,
  password_digest: "x", role: :member,
  created_at: Time.utc, updated_at: Time.utc)
begin
  dup.save!
  puts "FAIL duplicate email saved?!"
rescue e : ActiveRecord::RecordNotUnique
  puts "OK   duplicate email -> #{e.class.name}"
rescue e
  puts "FAIL duplicate email -> #{e.class.name}: #{e.message.to_s[0, 80]}"
end
