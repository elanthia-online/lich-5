{
  schema_version: 3,
  name: "faceless dark-swathed myling",
  noun: "myling",
  url: "",
  picture: "",
  level: nil,
  family: "",
  type: "Biped",
  undead: true,
  blood: nil,
  bones: nil,
  limbs: nil,
  witherable: nil,
  sympathy: nil,
  muggable: nil,
  sleepable: nil,
  boss: false,
  boss_type: nil,
  otherclass: [
    "Non-corporeal undead"
  ],
  bcs: nil,
  max_hp: 300,
  speed: nil,
  height: nil,
  size: "",
  areas: [
    {
      name: "The Giantroad",
      uids: [4427001..4427006]
    },
    {
      name: "Crystalhall",
      uids: [4427101..4427113, 4427115..4427117, 4427151..4427152, 4427154..4427157]
    }
  ],
  attack_attributes: {
    physical_attacks: [
      {
        name: "Bite",
        as: (400..598)
      },
      {
        name: "Charge",
        as: (450..577)
      },
      {
        name: "Embrace",
        as: (499..534)
      }
    ],
    bolt_spells: [],
    warding_spells: [
      {
        name: "Unidentified (malevolent glare)",
        cs: (442..469)
      },
      {
        name: "Unidentified (shadowy hand)",
        cs: (457..469)
      }
    ],
    offensive_spells: [],
    maneuvers: [
      {
        name: "Tackle"
      },
      {
        name: "Close in"
      }
    ],
    special_abilities: [],
    special_notes: [
      "Blends with the darkness when attacked and reappears several paces away, leaving the attacker out of position.",
      "Radiates a wave of dread and can darken the room."
    ]
  },
  defense_attributes: {
    asg: nil,
    immunities: [
      "puncture"
    ],
    melee: (396..865),
    ranged: nil,
    bolt: nil,
    udf: nil,
    bar_td: nil,
    cle_td: nil,
    emp_td: (417..476),
    pal_td: nil,
    ran_td: nil,
    sor_td: nil,
    wiz_td: nil,
    mje_td: nil,
    mne_td: nil,
    mjs_td: nil,
    mns_td: nil,
    mnm_td: nil,
    defensive_spells: [],
    defensive_abilities: [
      "Shadow evasion"
    ],
    special_defenses: []
  },
  special_other: nil,
  abilities: [],
  alchemy: [],
  abilities_misc: [],
  equipment: [],
  treasure: {
    coins: true,
    magic_items: true,
    gems: true,
    boxes: nil,
    skin: nil,
    other: nil,
    armaments: nil,
    transmogs: nil
  },
  messaging: {
    description: [],
    arrival: [
      "A faceless dark-swathed myling hurtles in, its tiny feet making no sound."
    ],
    flee: [
      "Its tiny feet making no sound, a faceless dark-swathed myling hurtles {direction}."
    ],
    death: [
      "Amber light belches from the myling's eyes and maw in a scorching eruption, its shadowy form undulating madly before going pathetically still."
    ],
    decay: [
      "Swirling threads of impenetrable shadow rise from a faceless dark-swathed myling's body, dissipating until the myling is no more."
    ],
    search: [],
    spell_prep: [
      "A faceless dark-swathed myling opens its yawning, glowing maw.  Its incantation fragments into a discordant chorus of cries."
    ],
    stun_break: [],
    stand: [
      "A faceless dark-swathed myling levitates on a current of shadows until it is standing once again."
    ],
    ambient: [
      "A faceless dark-swathed myling's spindly body trembles fearfully as it lets out a pitiful, mewling cry.",
      "A faceless dark-swathed myling shudders awake and blinks its glowing eyes owlishly."
    ],
    attacks: {
      bite: [
        "A faceless dark-swathed myling's gash-like mouth belches otherworldly amber light as it gnashes at you!"
      ],
      charge: [
        "A faceless dark-swathed myling races toward you, spindly arms outstretched!"
      ],
      embrace: [
        "A faceless dark-swathed myling rushes at you, trying to trap you in a desperate embrace!"
      ],
      tackle: [
        "A faceless dark-swathed myling hurls itself at you with a shriek of childlike desperation!"
      ],
      close_in: [
        "A faceless dark-swathed myling totters toward you on spindly legs, trying to press close to you as if for warmth or comfort."
      ],
      glare: [
        "A faceless dark-swathed myling glares malevolently at you."
      ],
      shadowy_hand: [
        "A faceless dark-swathed myling stretches a shadowy hand toward you!"
      ],
      dread: [
        "A faceless dark-swathed myling's eyes yawn into maddening pools of molten gold, and a wave of terrible dread emanates outward from its stunted form!"
      ],
      darkness: [
        "Darkness unfurls from around a faceless dark-swathed myling like an inky cloak, spreading through the area in an ebon pall.  The area becomes darker."
      ],
      shadow_evasion: [
        "A faceless dark-swathed myling blends with the surrounding darkness as you try to attack it, materializing several paces away and leaving you dangerously out of position!"
      ],
      shadow_pass: [
        "At the last instant, the myling's form dissolves into incorporeal shadows, passing through you in a searing, icy wave that fills your muscles with cold languor!"
      ]
    },
    info: {
      general: [
        "Measured from December 2026 session logs (one Empath, melee). The ranges include readings taken while the creature was stunned, prone or under a debuff, so the low end of each is below its normal value.",
        "Takes hits on the non-corporeal critical table and is immune to punctures; no skin was ever offered. Undead: holy fire flares land on it. 266 individuals all showed 300 hit points."
      ],
      class_tips: {
        cleric: [],
        paladin: [],
        ranger: [],
        bard: [],
        wizard: [],
        empath: [],
        rogue: [],
        warrior: [],
        sorcerer: []
      },
      miscellany: []
    },
    triggers: {}
  }
}
