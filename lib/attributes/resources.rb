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

    # Stores the shadow essence count the game sends in its resources dialog.
    # It is exact, so from then on {adjust_shadow_essence} does nothing: the
    # same change would otherwise be counted twice.
    #
    # @param count [Integer] shadow essence held
    # @return [void]
    def self.report_shadow_essence(count)
      @shadow_essence_reported = true
      Lich::Gemstone::Infomon.set('resources.shadow_essence', count)
    end

    # Adjusts the shadow essence count from a game message, until the game has
    # sent the count itself (see {report_shadow_essence}).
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
