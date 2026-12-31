{
  schema_version: 3,
  name: "titanic stygian roc",
  noun: "roc",
  url: "",
  picture: "",
  level: nil,
  family: "Bird",
  type: "Avian",
  undead: false,
  blood: true,
  bones: true,
  limbs: nil,
  witherable: nil,
  sympathy: nil,
  muggable: nil,
  sleepable: nil,
  boss: false,
  boss_type: nil,
  otherclass: [],
  bcs: nil,
  max_hp: 750,
  speed: nil,
  height: nil,
  size: "",
  areas: [
    {
      name: "The Giantroad",
      uids: [4427001..4427006]
    }
  ],
  attack_attributes: {
    physical_attacks: [
      {
        name: "Claw",
        as: (685..746)
      },
      {
        name: "Beak",
        as: (694..697)
      }
    ],
    bolt_spells: [],
    warding_spells: [],
    offensive_spells: [],
    maneuvers: [
      {
        name: "Talon swoop"
      },
      {
        name: "Snow kick"
      },
      {
        name: "Wing buffet"
      },
      {
        name: "Shriek"
      }
    ],
    special_abilities: [],
    special_notes: [
      "Flies out of melee reach until it is brought down.",
      "Carries a duskblade or an alchemist as a rider, who falls or jumps clear when the roc drops.",
      "Seen only on the Giantroad, never inside Crystalhall."
    ]
  },
  defense_attributes: {
    asg: nil,
    immunities: [],
    melee: (461..902),
    ranged: nil,
    bolt: nil,
    udf: nil,
    bar_td: nil,
    cle_td: nil,
    emp_td: (489..513),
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
    defensive_abilities: [],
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
    skin: "a pure black roc feather",
    other: nil,
    armaments: nil,
    transmogs: nil
  },
  messaging: {
    description: [],
    arrival: [
      "The shadow of a titanic stygian roc blots out the sky overhead, the colossal raptor circling on immense wings before beginning an unerring spiral toward the earth.",
      "Wind buffets the area as a titanic stygian roc swoops in on vast wings.",
      "Wind buffets the area as a titanic stygian roc swoops in on vast wings, urged on by the duskblade riding it."
    ],
    flee: [],
    death: [
      "A titanic stygian roc gives a few thunderous flaps of its wings, but the motions are spastic and uncontrolled as it surrenders to death.",
      "A titanic stygian roc collapses to the ground in a clamorous collision of brittle bones.  Its eyes quest frantically for a few instants more until they go hollow in death's embrace."
    ],
    decay: [
      "The vast form of the stygian roc seems to collapse in upon itself as a rain of plumage swirls lazily through the air.  The roc collapses into fine dust, bones and all."
    ],
    search: [],
    spell_prep: [],
    stun_break: [],
    stand: [
      "A titanic stygian roc scrabbles at the ground with its huge talons as it struggles to get upright, hindered by its immense size."
    ],
    ambient: [],
    attacks: {
      claw: [
        "Swooping low on a current of air, a titanic stygian roc rakes at you from above with its immense claws!"
      ],
      beak: [
        "A titanic stygian roc goes into a divebomb and snaps at you with its colossal beak!"
      ],
      talon_swoop: [
        "Talons outstretched, a titanic stygian roc streaks past overhead, its vast shadow blotting out the light.  It swoops low, straining for you with a colossal claw!"
      ],
      snow_kick: [
        "A titanic stygian roc gives quick assessment to its surroundings, then hauls back with one foot and lets it fly!"
      ],
      wing_buffet: [
        "The shadow of a titanic stygian roc spreads across the ground as it unfurls its wings, then brings them forward with a thunderous clap.  Wind kicks up dust and detritus in a stinging assault!"
      ],
      shriek: [
        "A titanic stygian roc opens its beak in an ear-splitting shriek, the deafening sound pealing out over the field of battle."
      ]
    },
    info: {
      general: [
        "Measured from December 2026 session logs (one Empath, melee). The ranges include readings taken while the creature was stunned, prone or under a debuff, so the low end of each is below its normal value.",
        "33 individuals all showed 750 hit points. Fewer rolls than the others: 10 attacks on the hunter, 38 swings and 9 casts against it.",
        "While it flies, a melee attack on it is answered with \"A titanic stygian roc is flying far out of your reach!\" (678 times)."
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
