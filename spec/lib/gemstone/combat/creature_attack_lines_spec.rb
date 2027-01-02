# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'gemstone/combat/defs/attacks'
require 'gemstone/combat/parser'

# Creature attack lines lifted from GSIV session logs (2026-01..2027-01),
# links intact, ids and names replaced. None of them matched a def: the
# roll, the damage and the crits that follow had no event to attach to.
RSpec.describe Lich::Gemstone::Combat::Parser do
  def cre(noun, name, article = 'A', id = 351_000_001)
    %(<pushBold/>#{article} <a exist="#{id}" noun="#{noun}">#{name}</a><popBold/>)
  end

  def pro(noun, word, id = 351_000_001) = %(<pushBold/><a exist="#{id}" noun="#{noun}">#{word}</a><popBold/>)

  let(:ally) { '<a exist="-10966483" noun="Nisugi">Nisugi</a>' }

  # expected name, the creature, its line
  inbound = [
    [:natural, 'bloody halfling cannibal', "%<c>s hurtles at you, swinging wildly with a <a exist=\"351000009\" noun=\"dagger\">twisted obsidian dagger</a>!"],
    [:natural, 'bloody halfling cannibal', "%<c>s throws %<his>s wiry arms around you, fueled by panicked hunger!"],
    [:natural, 'bloody halfling cannibal', "%<c>s hammers blindly at you with grimy little fists!"],
    [:natural, 'savage fork-tongued wendigo', "%<cs>s jaw unhinges as it tries to ravage you with %<its>s shark-like teeth!"],
    [:natural, 'war griffin', "%<c>s tries to spear you with %<its>s beak!"],
    [:natural, 'moor eagle', "%<c>s tries to impale you on %<its>s beak!"],
    [:natural, 'immense gold-bristled hinterboar', "Murder in %<its>s eyes, %<lc>s tries to gore you with %<its>s tusks!"],
    [:natural, 'immense gold-bristled hinterboar', "Rearing up on %<its>s hind legs, %<lc>s stomps at you with %<its>s huge hooves!"],
    [:natural, 'heavily armored battle mastodon', "%<c>s rears back and tries to stomp you with a great foot!"],
    [:natural, 'greater construct', "%<c>s raises %<its>s massive foot and attempts to smash you!"],
    [:natural, 'kelp-tangled coral golem', "%<c>s slowly raises a seaweed-tangled foot and tries to stomp down on you!"],
    [:natural, 'kelp-tangled coral golem', "%<c>s spreads mighty arms of jagged coral and tries to crush you in a jagged embrace!"],
    [:natural, 'scaly needle-toothed trenchling', "Gurgling in a guttural, wet tongue, %<lc>s flails with a webbed claw at you!"],
    [:natural, 'scaly needle-toothed trenchling', "Opening %<his>s mouth wide to reveal countless rows of teeth, %<lc>s gnashes at you!"],
    [:natural, 'horrific magna vereri', "%<c>s gnashes at you with a mouth full of rotting teeth!"],
    [:natural, 'horrific magna vereri', "%<c>s launches %<self>s at you with a desperate cry!"],
    [:natural, 'faceless dark-swathed myling', "%<cs>s gash-like mouth belches otherworldly amber light as %<it>s gnashes at you!"],
    [:natural, 'bloated kiramon broodtender', "%<cs>s mandibles spread viciously wide as %<it>s tries to savage you!"],
    [:natural, 'sleek black kiramon stalker', "Without warning, %<lc>s glides from the shadows and twists fluidly to spear you with %<its>s barbed stinger!"],
    [:natural, 'sleek black kiramon stalker', "%<c>s twists fluidly to spear you with %<its>s barbed stinger!"],
    [:natural, 'gigantic lightning whelk', "Gliding on a trail of shimmering mucus, %<lc>s throbs forward and tries to engulf you!"],
    [:natural, 'amaranthine kraken tentacle', "%<c>s whips toward you and tries to engulf you in %<its>s powerful coils!"],
    [:natural, 'mud wasp', "%<c>s stabs at you with its stinger!"],
    [:natural, 'translucent kiramon strandweaver', "%<c>s sprays an intricate mesh of clinging gossamer at you!"],
    [:natural, 'tattooed gigas berserker', "%<c>s glares at you and lets out a nerve-shattering bellow!"],
    [:natural, 'triton executioner', "%<c>s cuts %<his>s leg swiftly through the water at you and connects!"],
    [:hamstring, 'jungle feyling', "With a quick lunge, %<lc>s tries to hamstring you with %<his>s <a exist=\"351000009\" noun=\"fist-scythe\">fist-scythe</a>!"],
    [:hamstring, 'chitinous kiramon myrmidon', "With a quick lunge, %<lc>s tries to hamstring you with %<its>s pincer!"],
    [:creature_spell, 'siren', "%<c>s focuses a soothing melody towards you!"],
    [:creature_spell, 'siren', "%<c>s gazes upon you lovingly and blows a soft kiss toward you."],
    [:creature_spell, 'moor witch', "%<c>s screams an angry torrent of curses and points at you!"],
    [:creature_spell, 'ethereal triton sentry', "%<c>s points an ethereal, clawed finger toward you!"],
    [:creature_spell, 'Ithzir seer', "%<c>s raises %<his>s hand, then slowly lets it descend toward you!"],
    [:creature_spell, 'translucent kiramon strandweaver', "%<c>s spins a web of gleaming ethereal threads, which hurtle toward you in a coruscating wave!"],
    [:bolt, 'Ithzir adept', "%<c>s unleashes a bolt of churning air at you!"],
    [:conch_blast, 'triton combatant', "%<c>s draws forth a silver-spined dextral conch shell and brings it to %<his>s bulbous lips.  A terrible, blaring force rumbles forth from the shell, rattling your frame to its very core!"],
    [:conch_blast, 'spectral triton defender', "%<c>s draws forth a silver-spined dextral conch shell and brings it to %<his>s bulbous lips.  The shell emits a screeching cacophony of noise, grating fiercely on your senses!"],
    [:conch_blast, 'triton combatant', "%<c>s draws forth a silver-spined dextral conch shell and brings it to %<his>s bulbous lips.  Somber sounds of depression emanate from the shell as a descending blatting sound reaches your ears."],
    [:tail_slam, "roa'ter", "%<c>s lifts up the end of %<its>s huge tail and slams it into the floor, shaking everything violently!"]
  ].freeze

  inbound.each do |name, full, template|
    it "reads \"#{template.gsub(/%<\w+>s/, '..')[0, 70]}\" as #{name}, aimed at us" do
      noun = full.split.last
      article = full.match?(/\A[aeiouI]/) ? 'An' : 'A'
      line = format(template,
                    c: cre(noun, full, article), lc: cre(noun, full, article.downcase), cs: cre(noun, "#{full}'s", article),
                    his: pro(noun, 'his'), its: pro(noun, 'its'), it: pro(noun, 'it'), self: pro(noun, 'herself'))
      attack = described_class.parse_attack(line)
      expect(attack).to include(name: name, inbound: true)
      expect(attack[:attacker]).to include(id: 351_000_001, noun: noun)
    end
  end

  describe 'aimed at someone else' do
    let(:warg) { cre('warg', 'niveous giant warg', 'a', 351_000_002) }

    it 'names the other player, not us, for a creature swing' do
      attack = described_class.parse_attack("#{cre('mastodon', 'heavily armored battle mastodon')} rears back and tries to stomp #{ally} with a great foot!")
      expect(attack).to include(name: :natural, foreign_target: true)
      expect(attack).not_to include(:inbound)
      expect(attack[:attacker]).to include(id: 351_000_001, noun: 'mastodon')
    end

    it "reads a player's war cry and Hand of Tonis with the creature as the target" do
      cry = described_class.parse_attack("#{ally} glares at #{warg} and lets out a nerve-shattering bellow!")
      expect(cry[:attacker]).to include(id: -10_966_483)
      expect(cry[:target]).to include(id: 351_000_002, noun: 'warg')
      bolt = described_class.parse_attack("#{ally} unleashes a bolt of churning air at #{warg}!")
      expect(bolt).to include(name: :bolt)
      expect(bolt[:target]).to include(id: 351_000_002)
    end
  end

  describe 'wordings that already had a def' do
    let(:cannibal) { cre('cannibal', 'bloody halfling cannibal', 'a') }

    it "leaves the cannibal's ambush forms with the ambush def" do
      dagger = '<a exist="351000009" noun="dagger">twisted obsidian dagger</a>'
      hurtle = described_class.parse_attack("With an ululating shriek, #{cannibal} leaps from the shadows and hurtles at you, swinging wildly with a #{dagger}!")
      arms = described_class.parse_attack("With an ululating shriek, #{cannibal} leaps from the shadows and throws #{pro('cannibal', 'her')} wiry arms around you, fueled by panicked hunger!")
      expect([hurtle[:name], arms[:name]]).to eq(%i[ambush ambush])
      expect(hurtle[:attacker]).to include(noun: 'cannibal')
    end

    it 'leaves the warg jaws hamstring and the tusk spear as they were' do
      warg = cre('warg', 'niveous giant warg', 'a')
      jaws = described_class.parse_attack("With a quick lunge, #{warg} tries to hamstring you with #{pro('warg', 'its')} jaws!")
      expect(jaws).to include(name: :hamstring, inbound: true)
      tusks = described_class.parse_attack("#{cre('mastodon', 'heavily armored battle mastodon')} tries to spear you with #{pro('mastodon', 'its')} enormous tusks!")
      expect(tusks).to include(name: :natural, inbound: true)
    end
  end

  describe 'lead-in lines' do
    it 'does not read a line that only leads in to an attack the defs already know' do
      seer = cre('seer', 'Ithzir seer', 'An')
      expect(described_class.parse_attack("#{seer} suddenly opens #{pro('seer', 'her')} eyes and stares directly at you!")).to be_nil
      harbinger = cre('harbinger', 'Sheruvian harbinger')
      expect(described_class.parse_attack("#{harbinger} raises a pale arm at you!")).to be_nil
    end
  end
end
