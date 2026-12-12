module Lich
  module Common
    module Account
      @@name ||= nil
      @@subscription ||= nil
      @@game_code ||= nil
      @@members ||= {}
      @@character ||= nil

      def self.name
        @@name
      end

      def self.name=(value)
        @@name = value
      end

      def self.character
        @@character
      end

      def self.character=(value)
        @@character = value
      end

      def self.subscription
        @@subscription
      end

      def self.type
        if XMLData.game.is_a?(String) && XMLData.game =~ /^GS/
          Infomon.get("account.type")
        end
      end

      def self.subscription=(value)
        if value =~ /(NORMAL|PREMIUM|TRIAL|INTERNAL|FREE)/
          @@subscription = Regexp.last_match(1)
        end
      end

      def self.game_code
        @@game_code
      end

      def self.game_code=(value)
        @@game_code = value
      end

      def self.members
        @@members
      end

      # Stores the account's characters from a raw EAccess C reply. The reply is
      # split by EAccess.parse_character_entries, the one C-reply parser, so an
      # instance with no characters ("C\t0\t1\t0\t1") gives no members rather
      # than fake ones made from the header's counts. Only EAccess.auth calls
      # this, so EAccess is always loaded.
      #
      # @param value [String] raw C command response from the server
      # @return [void]
      def self.members=(value)
        @@members = Lich::Common::Authentication::EAccess.parse_character_entries(value).to_h
      end

      def self.characters
        @@members.values
      end
    end
  end
end
