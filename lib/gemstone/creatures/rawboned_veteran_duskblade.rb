{
  schema_version: 3,
  name: "rawboned veteran duskblade",
  noun: "duskblade",
  url: "",
  picture: "",
  level: nil,
  family: "Humanoid",
  type: "Biped",
  undead: false,
  blood: true,
  bones: nil,
  limbs: nil,
  witherable: nil,
  sympathy: nil,
  muggable: nil,
  sleepable: nil,
  boss: false,
  boss_type: nil,
  otherclass: [],
  bcs: nil,
  max_hp: 375,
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
      uids: [4427101..4427113, 4427115..4427116, 4427151..4427152, 4427154..4427157]
    }
  ],
  attack_attributes: {
    physical_attacks: [
      {
        name: "Longsword",
        as: (533..633)
      }
    ],
    bolt_spells: [],
    warding_spells: [],
    offensive_spells: [],
    maneuvers: [
      {
        name: "Groin kick"
      },
      {
        name: "Shoulder rush"
      },
      {
        name: "Reversed-grip strike"
      },
      {
        name: "Black powder bottle"
      },
      {
        name: "Flurry of strikes"
      }
    ],
    special_abilities: [],
    special_notes: [
      "Can haul itself onto the back of a titanic stygian roc as it swoops low.",
      "Picks up weapons lying in the room."
    ]
  },
  defense_attributes: {
    asg: nil,
    immunities: [],
    melee: (324..742),
    ranged: nil,
    bolt: nil,
    udf: nil,
    bar_td: nil,
    cle_td: nil,
    emp_td: (387..417),
    pal_td: nil,
    ran_td: nil,
    sor_td: nil,
    wiz_td: nil,
    mje_td: nil,
    mne_td: nil,
    mjs_td: nil,
    mns_td: nil,
    mnm_td: nil,
    defensive_spells: [
      "Troll's Blood (1125)"
    ],
    defensive_abilities: [],
    special_defenses: []
  },
  special_other: nil,
  abilities: [],
  alchemy: [],
  abilities_misc: [],
  equipment: [
    "a suit of blackened ora chainmail",
    "an indigo urglaes longsword with an ebony griffin pommel"
  ],
  treasure: {
    coins: true,
    magic_items: true,
    gems: true,
    boxes: true,
    skin: nil,
    other: nil,
    armaments: nil,
    transmogs: nil
  },
  messaging: {
    description: [],
    arrival: [
      "A rawboned veteran duskblade marches in, {pronoun} coming heralded by the tenebrous fabric of {pronoun} billowing cloak.",
      "Cloak billowing behind {pronoun}, a rawboned veteran duskblade steps in.  {Pronoun} surveys the surroundings with a skilled eye before charging into the fray, shadows swirling in {pronoun} wake."
    ],
    flee: [
      "A rawboned veteran duskblade marches {direction}, {pronoun} cloak billowing behind {pronoun} in a swirl of tenebrous fabric."
    ],
    death: [
      "The duskblade struggles, reaching out with one hand.  Life goes out of {pronoun} body, and {pronoun} collapses to the floor, motionless.",
      "The duskblade struggles, reaching out with one hand.  Life goes out of {pronoun} body, and {pronoun} collapses to the ground, motionless.",
      "For an instant, a rawboned veteran duskblade's wounds begin to knit, and it looks as though {pronoun} will successfully cling to life.  Then, the reality of death overcomes the influence of Troll's Blood."
    ],
    decay: [
      "A pall of shadow falls over a rawboned veteran duskblade's form, leaving nothing behind."
    ],
    search: [],
    spell_prep: [],
    stun_break: [
      "With fortitude born from a long history of battle, a rawboned veteran duskblade shakes {pronoun} head to clear it.",
      "A rawboned veteran duskblade shudders violently before visibly recovering from its stunned state."
    ],
    stand: [
      "A rawboned veteran duskblade rolls to {pronoun} feet fluidly in a display of athletic prowess."
    ],
    ambient: [
      "A rawboned veteran duskblade lifts a hand to shield {pronoun} gaze and surveys the surroundings with a tactical eye."
    ],
    attacks: {
      attack: [
        "Advancing with brutal efficiency, a rawboned veteran duskblade expertly swings {pronoun} {weapon} at you!"
      ],
      groin_kick: [
        "A rawboned veteran duskblade kicks at your groin!"
      ],
      shoulder_rush: [
        "A rawboned veteran duskblade dips {pronoun} shoulder and rushes towards you!"
      ],
      reversed_grip_strike: [
        "A rawboned veteran duskblade reverses {pronoun} grip on {pronoun} {weapon} and darts toward you at an angle!"
      ],
      black_powder: [
        "A rawboned veteran duskblade hurls a bottle of sinister black powder at you!"
      ],
      flurry: [
        "Eyes fixed on you, a rawboned veteran duskblade hurtles into a fury of precise, merciless strikes!"
      ],
      mount_roc: [
        "As a titanic stygian roc plunges low on outstretched wings, a rawboned veteran duskblade catches hold of a trailing covert and hauls {pronoun} up onto the roc's back, settling between its shoulders."
      ]
    },
    info: {
      general: [
        "Measured from December 2026 session logs (one Empath, melee). The ranges include readings taken while the creature was stunned, prone or under a debuff, so the low end of each is below its normal value.",
        "286 individuals all showed 375 hit points."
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
