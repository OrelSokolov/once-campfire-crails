require "./application_record"
class Search < ApplicationRecord
  belongs_to :user

  after_create :trim_recent_searches

  scope(:ordered) { order("updated_at DESC") }

  # find_or_create_by(query: query).touch through the user's association:
  # a repeated query moves to the top instead of inserting a duplicate.
  def self.record(user : User, query : String) : self
    if (existing = where("user_id = ? AND query = ?", user.id!, query).take)
      existing.touch
      existing
    else
      search = new(user_id: user.id!, query: query,
        created_at: Time.utc, updated_at: Time.utc)
      search.save!
      search
    end
  end

  private def trim_recent_searches : Nil
    u = user.not_nil!
    u.searches.excluding(u.searches.ordered.limit(10)).destroy_all
  end
end
