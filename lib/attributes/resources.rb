module Lich
  module Resources
    def self.weekly
      Lich::Gemstone::Infomon.get('resources.weekly')
    end

    def self.total
      Lich::Gemstone::Infomon.get('resources.total')
    end

    def self.suffused
      Lich::Gemstone::Infomon.get('resources.suffused')
    end

    def self.type
      Lich::Gemstone::Infomon.get('resources.type')
    end

    def self.voln_favor
      Lich::Gemstone::Infomon.get('resources.voln_favor')
    end

    def self.covert_arts_charges
      Lich::Gemstone::Infomon.get('resources.covert_arts_charges')
    end

    def self.shadow_essence
      Lich::Gemstone::Infomon.get('resources.shadow_essence')
    end

    # Stores values from the game's resources dialog, as sent (see
    # Lich::Gemstone::XMLDelta.resources_dialog). A missing value leaves the
    # stored one alone.
    #
    # A shadow essence count is exact, so from then on {adjust_shadow_essence}
    # does nothing: the same change would otherwise be counted twice.
    #
    # @param type [String, nil] the profession's resource, e.g. "Necrotic Energy"
    # @param counts [Hash{Symbol=>String, nil}] :weekly, :total, :suffused,
    #   :voln_favor, :covert_arts_charges or :shadow_essence
    # @return [void]
    def self.report(type: nil, **counts)
      Lich::Gemstone::Infomon.set('resources.type', type) unless type.to_s.empty?
      counts.compact.each { |name, count| Lich::Gemstone::Infomon.set("resources.#{name}", count.to_i) }
      @shadow_essence_reported = true if counts[:shadow_essence]
    end

    # Adjusts the shadow essence count from a game message, until the game has
    # sent the count itself (see {report}).
    #
    # @param change [Integer] essence gained, or negative for spent
    # @return [void]
    def self.adjust_shadow_essence(change)
      return if @shadow_essence_reported

      Lich::Gemstone::Infomon.set('resources.shadow_essence', (shadow_essence.to_i + change).clamp(0, 5))
    end

    def self.check(quiet = false)
      Lich::Util.issue_command('resource', /^Health: \d+\/(?:<pushBold\/>)?\d+(?:<popBold\/>)?\s+Mana: \d+\/(?:<pushBold\/>)?\d+(?:<popBold\/>)?\s+Stamina: \d+\/(?:<pushBold\/>)?\d+(?:<popBold\/>)?\s+Spirit: \d+\/(?:<pushBold\/>)?\d+/, /<prompt/, silent: true, quiet: quiet)
      return [self.weekly, self.total, self.suffused]
    end
  end
end
