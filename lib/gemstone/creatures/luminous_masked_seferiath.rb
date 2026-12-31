{
  schema_version: 3,
  name: "luminous masked seferiath",
  noun: "seferiath",
  url: "",
  picture: "",
  level: nil,
  family: "",
  type: "Biped",
  undead: false,
  blood: true,
  bones: true,
  limbs: nil,
  witherable: nil,
  sympathy: nil,
  muggable: nil,
  sleepable: nil,
  boss: true,
  boss_type: nil,
  otherclass: [],
  bcs: nil,
  max_hp: 6250,
  speed: nil,
  height: nil,
  size: "",
  areas: [
    {
      name: "Crystalhall",
      uids: [4427102..4427102, 4427107..4427107, 4427115..4427117]
    }
  ],
  attack_attributes: {
    physical_attacks: [
      {
        name: "Weapon swing",
        as: (698..711)
      },
      {
        name: "Gauntleted fist",
        as: 651
      }
    ],
    bolt_spells: [
      {
        name: "Spear of light",
        as: (569..599)
      }
    ],
    warding_spells: [
      {
        name: "Unidentified (platinum ripple)",
        cs: 520
      }
    ],
    offensive_spells: [],
    maneuvers: [
      {
        name: "Wall of blue fire"
      },
      {
        name: "Hurled floor fragment"
      }
    ],
    special_abilities: [],
    special_notes: [
      "Heals itself: white-hot fire pours from its wounds and knits them.",
      "Breaks free of roots and holds.",
      "Flies. Arrives through a rift in the air. The game marks it as an Ascension boss.",
      "Picks up weapons lying in the room."
    ]
  },
  defense_attributes: {
    asg: nil,
    immunities: [],
    melee: (549..965),
    ranged: nil,
    bolt: nil,
    udf: nil,
    bar_td: nil,
    cle_td: nil,
    emp_td: 513,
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
      "Self-healing flames",
      "Ethereal sphere"
    ],
    special_defenses: []
  },
  special_other: nil,
  abilities: [],
  alchemy: [],
  abilities_misc: [],
  equipment: [
    "a colossal coraesine greatsword inlaid with leaping golden flames",
    "some dusky golden ringmail",
    "a resplendent cerulean cape clasped by circular flame talisman"
  ],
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
      "With a torturous and dizzying twist, the air nearby wrenches and swirls, giving way to a jagged opening illumined by strange stars beyond.  The majestic form of a luminous masked seferiath soars through on wings of light.  White-hot flames burst from beneath its flesh, wreathing it in a radiant nimbus."
    ],
    flee: [],
    death: [
      "Otherworldly shrieks scream from a thousand bodiless voices as a luminous masked seferiath dies.  Light erupts from its form, cruel and searing, burning its silhouette into the ground.  Spent, the remaining husk goes still and begins to smolder."
    ],
    decay: [
      "A luminous masked seferiath's flesh puffs away into clouds of ash, leaving behind only bones so black that they seem to drink the light.  Rifts and fissures peering into endless darkness yawn into being around the remains, dragging them from the world before screaming shut with a howl of wind."
    ],
    search: [],
    spell_prep: [
      "A luminous masked seferiath raises a gauntleted fist to the heavens, runes in colorless flame weaving between its fingertips."
    ],
    stun_break: [],
    stand: [
      "A luminous masked seferiath spreads radiant wings and rises to its feet on a gust of superheated air."
    ],
    ambient: [
      "A luminous masked seferiath lifts the featureless metal mask concealing its features.  Radiance escapes in a searing torrent, illuminating the glorious visage of the seferiath.",
      "Cerulean light pulses beneath a luminous masked seferiath's skin, feeding the radiant nimbus that wreathes its form."
    ],
    attacks: {
      attack: [
        "A luminous masked seferiath's powerful physique bunches majestically, and fire swirls down its arms as it swings its {weapon} at you!"
      ],
      fist: [
        "Taloned gauntlets trailing white flame, a luminous masked seferiath clenches a powerful fist and swings it at you!"
      ],
      spear_of_light: [
        "A luminous masked seferiath projects a thin spear of nacreous light at you!"
      ],
      niveous_flames: [
        "A luminous masked seferiath channels niveous flames down its arm as it splays its gauntleted fingers toward you!"
      ],
      platinum_ripple: [
        "Particles of dust and soot rise from the floor at a luminous masked seferiath's feet as it releases a pulsating, platinum ripple of energy toward you!"
      ],
      wall_of_fire: [
        "Rising high in the sky, a luminous masked seferiath unfurls its wings, engulfed by roiling curtains of cerulean flame.  The seferiath hurtles downward and streaks across the field of battle, bisecting it with a roaring wall of sky blue fire."
      ],
      self_heal: [
        "White-hot fire pours from a luminous masked seferiath's wounds, knitting torn flesh and restoring its ravaged form in a blaze of cerulean radiance."
      ],
      break_free: [
        "With a disdainful look on its face, a luminous masked seferiath mouths a single soundless syllable in a dead tongue.  The forces holding it unravel violently in a flash of searing light.",
        "The ground beneath a luminous masked seferiath blackens and cracks as it wrenches itself free of the forces rooting it to the spot."
      ]
    },
    info: {
      general: [
        "Measured from December 2026 session logs (one Empath, melee). The ranges include readings taken while the creature was stunned, prone or under a debuff, so the low end of each is below its normal value.",
        "Seven individuals, all at 6,250 hit points, in five Crystalhall rooms. Few rolls: 11 attacks on the hunter, 154 swings and 14 casts against it."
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
