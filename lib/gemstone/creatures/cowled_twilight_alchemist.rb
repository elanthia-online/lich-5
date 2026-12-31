{
  schema_version: 3,
  name: "cowled twilight alchemist",
  noun: "alchemist",
  url: "",
  picture: "",
  level: nil,
  family: "Humanoid",
  type: "Biped",
  undead: false,
  blood: true,
  bones: nil,
  limbs: true,
  witherable: nil,
  sympathy: nil,
  muggable: nil,
  sleepable: nil,
  boss: false,
  boss_type: nil,
  otherclass: [],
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
      uids: [4427101..4427113, 4427115..4427116, 4427151..4427152, 4427154..4427155, 4427157..4427157]
    }
  ],
  attack_attributes: {
    physical_attacks: [
      {
        name: "Thrown potion (fire)",
        as: (210..543)
      },
      {
        name: "Thrown potion (acid)",
        as: (456..566)
      }
    ],
    bolt_spells: [
      {
        name: "Lightning bolt",
        as: (441..541)
      },
      {
        name: "Chunk of ice",
        as: (491..501)
      },
      {
        name: "Stream of fire",
        as: 495
      }
    ],
    warding_spells: [
      {
        name: "Unidentified (completed sigil)",
        cs: (517..535)
      }
    ],
    offensive_spells: [],
    maneuvers: [
      {
        name: "Black powder bottle"
      },
      {
        name: "Zorchar grenade"
      }
    ],
    special_abilities: [],
    special_notes: [
      "Re-arrives in the room (\"Wait, wasn't she here already?\").",
      "Can teleport onto the back of a titanic stygian roc flying overhead.",
      "Sketches a moon sigil that bathes itself and its allies in light."
    ]
  },
  defense_attributes: {
    asg: nil,
    immunities: [],
    melee: (609..972),
    ranged: nil,
    bolt: nil,
    udf: nil,
    bar_td: nil,
    cle_td: nil,
    emp_td: (502..532),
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
      "Thurfel's Ward (503)"
    ],
    defensive_abilities: [],
    special_defenses: []
  },
  special_other: nil,
  abilities: [],
  alchemy: [],
  abilities_misc: [],
  equipment: [
    "a charcoal wool soutane with indigo moon buttons",
    "a twisted lor staff capped with an ebon crystal"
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
      "The clink of bottles and the smell of spent saltpeter herald the brisk footsteps of a cowled twilight alchemist, who strides in with calculating eyes and a smooth gait.",
      "With a clack and clatter of bottles, a cowled twilight alchemist strides in.",
      "A cowled twilight alchemist just arrived.  Wait, wasn't {pronoun} here already?"
    ],
    flee: [
      "A cowled twilight alchemist strides {direction}, {pronoun} vials and bottles clacking against one another.",
      "A cowled twilight alchemist strides {direction}, liquid seeping from several cracked vials and bottles."
    ],
    death: [
      "Something akin to disdain tugs at a cowled twilight alchemist's features as death spasms rock {pronoun} body.  {Pronoun} throes still, and {pronoun} moves no more."
    ],
    decay: [
      "Glass in one of a cowled twilight alchemist's pockets shatters, and a noxious, biting scent fills the air as {pronoun} body is consumed in a cloud of corrosive yellow smoke.  Mere seconds pass, and nothing remains but a brackish stain on the ground."
    ],
    search: [],
    spell_prep: [
      "A cowled twilight alchemist inscribes a burning blue-black sigil in the air as {pronoun} intones a low chant."
    ],
    stun_break: [
      "The vapors from one of a cowled twilight alchemist's potion bottles shake {pronoun} abruptly free of {pronoun} dazed state."
    ],
    stand: [
      "A cowled twilight alchemist clambers to {pronoun} feet, {pronoun} alchemical vials and bottles clacking together perilously."
    ],
    ambient: [
      "A cowled twilight alchemist unlimbers a vial from {pronoun} belt and shakes it, holding it up to the light to watch the bubbles within swirl and dance.",
      "A cowled twilight alchemist pulls {pronoun} cowl down further over {pronoun} brow so that only the faint glow of {pronoun} smoldering eyes illuminates the hard lines of {pronoun} face.",
      "A cowled twilight alchemist falls back in a swirl of dark fabrics, wary eyes watching for threats."
    ],
    attacks: {
      fire_potion: [
        "A cowled twilight alchemist hurls a greasy potion at you, and it explodes into a ball of smoky black flame!"
      ],
      acid_potion: [
        "A cowled twilight alchemist hurls a viscous green potion at you, and it detonates in a spray of corrosive acid!"
      ],
      lightning_bolt: [
        "A cowled twilight alchemist hurls a powerful lightning bolt at you!"
      ],
      chunk_of_ice: [
        "A cowled twilight alchemist hurls a chunk of ice at you!"
      ],
      stream_of_fire: [
        "A cowled twilight alchemist hurls a stream of fire at you!"
      ],
      sigil: [
        "A cowled twilight alchemist completes {pronoun} sigil with one hand while gesturing at you!"
      ],
      tainted_energy: [
        "A cowled twilight alchemist draws an ornate symbol in the air with the tip of one finger, and tainted blue-black energy gushes forth like pus from a lesion!"
      ],
      black_powder: [
        "A cowled twilight alchemist unlimbers a bottle of fine black powder and hurls it at the ground before you, shattering it!"
      ],
      grenade: [
        "A cowled twilight alchemist produces a hexagonal zorchar device with crystalline inserts.  {Pronoun} presses a concealed catch on it and hurls the device into the air.  Heralded by the scent of burning ozone, the grenade detonates in an eruption of arcing electricity!"
      ],
      moon_sigil: [
        "A cowled twilight alchemist sketches an ornate sigil in the air.  An illusory moon, shadowed and cloaked by midnight blue vapors, shimmers into being overhead, its light bathing the alchemist and {pronoun} allies."
      ],
      mount_roc: [
        "A cowled twilight alchemist produces a small, spherical device from within {pronoun} garb and fidgets with it.  {Pronoun} disappears in a swirl of smoke, only to materialize atop a titanic stygian roc flying overhead."
      ]
    },
    info: {
      general: [
        "Measured from December 2026 session logs (one Empath, melee). The ranges include readings taken while the creature was stunned, prone or under a debuff, so the low end of each is below its normal value.",
        "A dead one showed a completely severed arm on LOOK. 266 individuals all showed 300 hit points."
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
