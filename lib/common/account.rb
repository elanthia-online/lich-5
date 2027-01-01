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

      # XMLData.game values that differ from the login code of the same game
      # instance. XMLData.game is the game stream's settingsInfo +instance+,
      # which XMLParser renames for GemStone Prime (GS4 becomes GSIV); every
      # other live instance reports the same code it is logged in with.
      XML_GAME_LOGIN_CODES = { 'GSIV' => 'GS3' }.freeze

      # The game instance this session is on, in login-code form (GS3, GST,
      # GSF, DR, DRX, DRT, DRF), so one instance always gets one code (#2553).
      #
      # {game_code} is used when set: it is the code Lich authenticated with.
      # It is nil for a connection Lich did not authenticate itself (a launch
      # file from another launcher, for example); then the code is derived
      # from XMLData.game, once the game has sent it. XMLData.game itself is
      # unchanged: data directories, settings and scripts key on it.
      #
      # @return [String, nil] the login code, or nil while it is not known
      def self.login_game_code
        code = @@game_code.to_s
        return code unless code.empty?

        login_code_for_xml_game(defined?(XMLData) && XMLData.respond_to?(:game) ? XMLData.game : nil)
      end

      # Maps an XMLData.game value to its login code.
      #
      # @param game [String, nil] an XMLData.game value
      # @return [String, nil] the login code; nil for nil, an empty value, or
      #   'unknown' (XMLParser's placeholder when the game was not reported)
      def self.login_code_for_xml_game(game)
        game = game.to_s
        return nil if game.empty? || game == 'unknown'

        XML_GAME_LOGIN_CODES.fetch(game, game)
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
