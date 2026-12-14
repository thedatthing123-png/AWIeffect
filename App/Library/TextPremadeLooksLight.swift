import Foundation

extension TextPremadeLooks {
    static let light: [TextLookPreset] = [
        look("practical-tube", "Practical Tube Light", "Light", [0xF4ECD1,0xD5D9B0], angle:90, rim:[(0x9A8F67,1.5)], [lamp(0xDFC493,radius:23,gain:0.68)]),
        look("sunbeam-type", "Dusty Sunbeam", "Light", [0xC29A75,0xFCE4AB,0x975840], angle:-43, [shine(0xFFE9BF,126,41,Vec2(0.24,0.68),84),bloom(0xFFC99B,radius:24,strength:28,threshold:61)]),
        look("deep-pearl", "Deep Pearl Glow", "Light", [0xEADDE0,0xCEB9DD,0x8990CA], radial:true, glow:(0xB7AAE2,14,63),
             [("awi.deepGlow",["radius":n(38),"mix":n(58),"threshold":n(47),"tint":c(0xB6ADDE),"exposure":n(-0.16),"quality":.choice(0)])]),
        look("edge-amber", "Amber Edge Light", "Light", [0xC9693F,0x894A3E], angle:120, rim:[(0x3E232B,4)], [edgeLight(0xFFAE56,thickness:2.1,radius:13,gain:119)]),
        look("opalescent-rim", "Opalescent Rim", "Light", [0xF8D6DD,0xD2F1F0,0x576A90], angle:31, inner:(0x454768,3,4), [("awi15.prismGlow",["size":n(21),"intensity":n(47),"spread":n(11)])]),
        look("dish-reflection", "Dish Reflection", "Light", [0x9F967B,0x888572,0xD6CCAF], radial:true, letter:true, [shine(0xE8DCC3,51,-73,Vec2(0.60,0.25),135)]),
        look("backstage-spill", "Backstage Spill", "Light", [0xDDE0DB,0xB1D4C9], angle:67, rim:[(0x274049,2)], [("awi.volumetricBacklight",["center":p(0.77,0.82),"tint":c(0x8BB1AD),"spread":n(39),"haze":n(37),"intensity":n(51),"bleed":n(40)])]),
        look("flare-streak", "Horizontal Light Streak", "Light", [0xC8CEDE,0xF2F0DD,0x698DA9], angle:82, [repeatEdge(3,4,0,85),lamp(0x97B4DA,radius:18,gain:1.15,threshold:49),shine(0xF3F0DD,25,90,Vec2(0.27,0.50),88)]),
        look("mist-white", "White Through Mist", "Light", [0xF2F1E7,0xABBDCF], angle:91, cast:(0x374B61,8,14,145), [bloom(0xA7BBD1,radius:37,strength:42,threshold:53)]),
        look("neon-tube", "Worn Neon Tube", "Light", [0xCA8560,0xFBD090], angle:90, rim:[(0x6E3639,3)], [edgeLight(0xDC764E,thickness:1.7,radius:17,gain:91),lamp(0xF78C5C,radius:11,gain:0.43)]),
        look("carriage", "Carriage Lamp", "Light", [0xF3E0BA,0xB18A64], radial:true, cast:(0x312A29,10,6,142), [("awi.volumetricBacklight",["center":p(0.19,0.35),"tint":c(0xF5AF68),"spread":n(43),"haze":n(28),"occlusion":n(62),"intensity":n(51),"bleed":n(45)])])
    ]

    static let metal: [TextLookPreset] = [
        look("satin-steel", "Satin Steel", "Metal", [0x404A55,0xE8EEF0,0x7A8796,0xD3D6DC], angle:89, rim:[(0x293542,2.5)], [shine(0xD7EFFF,51,45,Vec2(0.68,0.38),68)]),
        look("old-brass", "Old Brass Lettering", "Metal", [0x4C351F,0xEDC475,0x9B7043,0xD7A358], angle:72, inner:(0x42271D,3,2.5), [shine(0xFFEABF,80,-26,Vec2(0.38,0.43),85),exposure(-0.12)]),
        look("polished-copper", "Polished Copper", "Metal", [0xFAD0A2,0x98513F,0xEB9261,0x592C30], angle:123, rim:[(0x562B28,2)], [shine(0xFFE0BE,30,8,Vec2(0.25,0.5),94)]),
        look("gunmetal", "Gunmetal Edge", "Metal", [0x8997AA,0x353A49,0x576476], angle:96, rim:[(0x222531,3)], [edgeLight(0xBECEDF,thickness:1.3,radius:9,gain:43),exposure(-0.18)]),
        look("silverleaf", "Silverleaf", "Metal", [0xF1EFE4,0x999996,0xCAC0B4,0x5E6565], angle:71, rim:[(0x343A3D,1.4)], [bloom(0xE1DDD0,radius:8,strength:18,threshold:58),shine(0xE4E8E8,39,111,Vec2(0.66,0.70),72)]),
        look("tin-badge", "Tin Badge", "Metal", [0x93A7AC,0xD9E2DA,0x4C6368], radial:true, letter:true, rim:[(0x30434B,3)], cast:(0x17262A,6,2,131), [shine(0xF6F6D9,56,-55,Vec2(0.31,0.33),82)]),
        look("forge-dark", "Dark Forge", "Metal", [0x474349,0x967F70,0x372F35], angle:51, rim:[(0x22191B,2.8)], [edgeLight(0xCB7A58,thickness:2,radius:12,gain:68)]),
        look("bronze-oxidized", "Oxidized Bronze", "Metal", [0x567666,0xB98A57,0x655344,0x324A50], angle:118, inner:(0x32443C,4,4), [inkPass(0x303C38,0x887452,0xC7AD82,pitch:3.8,offset:1.9,amount:38)]),
        look("pewter-label", "Pewter Nameplate", "Metal", [0x85888A,0xC9CECF,0x777E85], radial:true, rim:[(0x404346,2.8)], [("ae.posterize",["levels":n(12)]),shine(0xDFE0D5,93,5,Vec2(0.5,0.38),58)]),
        look("chrome-flicker", "Split Chrome", "Metal", [0xDCE5E8,0x495168,0xEEF3E8,0x778390], angle:88, rim:[(0x282F45,1.6)], [split(4,15),shine(0xF1F5EB,32,-44,Vec2(0.59,0.39),125)]),
        look("hammered-gold", "Hammered Gold", "Metal", [0xEFC572,0xAF833F,0x69432E], radial:true, letter:true, inner:(0x58362A,2.6,3.7), [("ae.posterize",["levels":n(16)]),bloom(0xEABA59,radius:14,strength:21,threshold:56)])
    ]

    static let cinema: [TextLookPreset] = [
        look("matte-film", "Matte Film Title", "Cinematic", [0xDADACB,0xBFB6A6], angle:85, cast:(0x181F2E,8,11,155), [bloom(0xC3BFB1,radius:13,strength:17,threshold:68)]),
        look("late-train", "Late Train Title", "Cinematic", [0xA9BDC5,0xFAE0BC,0x879CA6], angle:149, cast:(0x152232,6,8,158), [shine(0xFAD0AA,84,-25,Vec2(0.29,0.36),63)]),
        look("moonlit-lettering", "Moonlit Lettering", "Cinematic", [0xCBD3D9,0x54839D], angle:91, rim:[(0x203849,1.8)], [("awi.volumetricBacklight",["center":p(0.5,0.27),"tint":c(0x9CC3DD),"spread":n(42),"haze":n(19),"intensity":n(34),"bleed":n(32)])]),
        look("film-wash", "Film Wash", "Cinematic", [0xF7DEB9,0xBE896D], radial:true, cast:(0x482A28,7,8.5,169), [bloom(0xF3BA8C,radius:27,strength:30,threshold:54),exposure(0.15,gamma:0.88)]),
        look("storm-title", "Storm Title", "Cinematic", [0xB1C5D8,0x41586D,0x6C82A4], angle:-64, rim:[(0x253449,2.4)], [shine(0xC6D7F7,42,67,Vec2(0.56,0.46),76),echo(14,108,89)]),
        look("negative-slab", "Negative Slab", "Cinematic", [0xE6DDCC,0x9D9D97], angle:57, rim:[(0x2F2935,4)], [photoNegative(0xF7DEC2,0x3F364D,38,angle:38,amount:62)]),
        look("desert-card", "Desert Title Card", "Cinematic", [0xF5D294,0xA76553,0x673B3B], angle:106, inner:(0x502F39,2.7,5), [bloom(0xECAC76,radius:19,strength:24,threshold:51)]),
        look("screen-door", "Screen Door Credit", "Cinematic", [0xD8E0DA,0x658D84], angle:113, cast:(0x1E393A,9,1.2,180), [seam(37,53,11,-7,55),tube(35,52,0)]),
        look("ink-on-glass", "Ink on Black Glass", "Cinematic", [0xEBDFC7,0xBFC7C7,0x578287], angle:31, rim:[(0x253842,2)], [shine(0xF2E8D3,53,125,Vec2(0.67,0.43),88),echo(17,106,36,4)]),
        look("fogbank-credit", "Fogbank Credit", "Cinematic", [0xE1D8D8,0x8F98A5], radial:true, cast:(0x303247,10,21,169), [lamp(0xD5C1CB,radius:29,gain:0.37,threshold:58)]),
        look("process-shot", "Process Shot Yellow", "Cinematic", [0xF4E1A9,0xC0AD71,0xF2D78A], angle:105, rim:[(0x4C3C35,2)], [inkPass(0x4B3540,0xA68960,0xFFE2A1,pitch:4.4,offset:2.7,angle:47,amount:40),bloom(0xE6BE8D,radius:13,strength:17,threshold:55)])
    ]
}
