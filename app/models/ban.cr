require "./application_record"
class Ban < ApplicationRecord
  belongs_to :user

  validate :ip_address_is_public

  def self.banned?(ip_address : String?) : Bool
    return false unless ip = ip_address
    where("ip_address = ?", ip).exists?
  end

  private def ip_address_is_public : Nil
    ip = Socket::IPAddress.new(ip_address.to_s, 0)
    if ip.loopback? || ip.private? || ip.link_local?
      errors.add("ip_address", "cannot be a private or internal IP address")
    end
  rescue Socket::Error | ArgumentError
    errors.add("ip_address", "is not a valid IP address")
  end
end
