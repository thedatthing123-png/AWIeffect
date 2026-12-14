import Foundation

extension TextPremadeLooks {
    static let signal: [TextLookPreset] = [
        look("cvbs", "Composite Video Type", "Signal", [0xD6DAC8,0x91A29B], angle:106, rim:[(0x3A484C,2.5)], [tube(74,69,10),split(6,0)]),
        look("lip-sync", "Dropped Line", "Signal", [0xCACECF,0xA3C5C9], angle:62, rim:[(0x2F4054,2)], [seam(36,66,23,24,94)]),
        look("terminal-grid", "Green Terminal Plate", "Signal", [0xB7E1B8,0x65A68B,0x2E665F], angle:98, inner:(0x183D37,1.8,1.8), [tube(47,88,0),lamp(0x5DCD97,radius:9,gain:0.71,threshold:37)]),
        look("signal-bleed", "Signal Bleed", "Signal", [0xF5D9DC,0xAB9FCF,0x8BA9D1], angle:-24, cast:(0x414569,4,4,137), [split(8,20),("awi.sortBands",["threshold":n(35),"length":n(15),"mix":n(54)])]),
        look("film-splice", "Film Splice", "Signal", [0xF4E8D0,0xBC8F75,0x534A4F], angle:13, rim:[(0x442C3C,2.7)], [photoNegative(0xF7C4A1,0x583344,24,angle:18,amount:85),seam(24,64,9,9,71)]),
        look("receiver-blue", "Receiver Blue", "Signal", [0xF1DFDD,0x93A2DB,0x3F5189], angle:88, rim:[(0x273452,2.5)], [("awi.syncRoll",["speed":n(0),"offset":n(12),"phaseGap":n(-14),"mix":n(74),"pull":n(31)])]),
        look("prism-errors", "Prism Error Type", "Signal", [0xF6E0BD,0x85BCCE,0x7666A1], angle:56, [("awi15.prismGlow",["size":n(14),"spread":n(18),"intensity":n(56)]),ripple(7,39,93,146)]),
        look("line-mirror", "Scan Mirror Letters", "Signal", [0xE7DCCC,0xE2AAC0], angle:32, rim:[(0x53334D,2)], [seam(57,35,18,-23,79),echo(14,122,84,7)]),
        look("fax-backfeed", "Fax Backfeed", "Signal", [0xE5EBDA,0x8FA598,0x57675A], angle:91, inner:(0x253D38,1.3,2), [seam(22,72,13,10,75),("ae.posterize",["levels":n(7)])]),
        look("cached-serif", "Cached Serif", "Signal", [0xDBD9CF,0xB88986,0x737AA3], angle:44, cast:(0x2D2B45,6,2.7,101), [("awi.sortBands",["axis":.choice(1),"threshold":n(14),"length":n(19),"mix":n(72)]),split(4,79)]),
        look("warped-broadcast", "Warped Broadcast", "Signal", [0xEDD7D0,0xD290AA,0x604F85], radial:true, letter:true, rim:[(0x352C48,2)], [ripple(13,56,16,54),tube(44,42,13)])
    ]

    static let sticker: [TextLookPreset] = [
        look("cream-decals", "Cream Die Cut", "Sticker", [0xD49364,0xAD6347], angle:80, rim:[(0x6A3B37,2.3),(0xFFEFCE,7.1)], cast:(0x41222B,4,2.8,130), [exposure(0.08)]),
        look("bluelet", "Blue Letter Patch", "Sticker", [0xAED1D7,0x477789], angle:109, rim:[(0x173B52,3.3),(0xF2E3C8,6.1)], [echo(18,112,52,-5)]),
        look("vinyl-cream", "Cream Vinyl", "Sticker", [0xEFE5C8,0xC8AF80], radial:true, letter:true, rim:[(0x47393E,2.8),(0xD2AB79,6.4)], [shine(0xFFF2CA,55,31,Vec2(0.38,0.37),63)]),
        look("leaf-label", "Leaf Label", "Sticker", [0xD4DCB0,0x8EA270,0x517B66], angle:51, rim:[(0x38514A,2.7),(0xD9D8A1,6.5)], [inkPass(0x334B3B,0x86A165,0xEFF0C1,pitch:3,offset:1.5,amount:29)]),
        look("candy-edge", "Candy Edge", "Sticker", [0xFBE6DB,0xDD8C9E,0xB35579], angle:120, rim:[(0x69375E,3.4),(0xFCD9D4,7.5)], [bloom(0xE7A2B0,radius:13,strength:29,threshold:66)]),
        look("skeuomorph", "Embossed Patch", "Sticker", [0xBDB5E5,0x817AA4,0x565D83], radial:true, letter:true, rim:[(0x322E51,3),(0xB5AAD4,5.8)], inner:(0x31294D,3.5,2.8), [shine(0xE0DFFF,39,132,Vec2(0.32,0.58),66)]),
        look("traveler", "Traveler Badge", "Sticker", [0xF1D7A7,0xD59A52,0xA05635], angle:86, rim:[(0x704935,2.8),(0xF9E2B0,7)], [repeatEdge(3,4,26,53)]),
        look("outline-note", "Outline Note", "Sticker", [0xF3EFE0], rim:[(0x4C5659,1.5),(0xFCF3DC,4.9),(0x21272D,7.8)], [exposure(-0.09,gamma:0.94)]),
        look("comic-roundel", "Comic Roundel", "Sticker", [0xF0FFDB,0xBCCB71,0x556D54], radial:true, rim:[(0x3D5652,4.2),(0xD9DDA8,8.1)], [echo(18,105,65,5),ripple(3.1,73,15,99)]),
        look("ticket-edge", "Ticket Edge", "Sticker", [0xDECDAF,0x9EA7A3], angle:164, rim:[(0x333C4F,2.6),(0xC6CFB4,5.9)], [seam(29,64,14,-4,55)]),
        look("bubble-label", "Bubble Label", "Sticker", [0xE6C3B1,0xCD817D,0x8F4F69], radial:true, letter:true, rim:[(0x623247,2.1),(0xE6B6A1,5.4)], [shine(0xFCE5D0,65,45,Vec2(0.31,0.34),88)])
    ]

    static let lyric: [TextLookPreset] = [
        look("single-verse", "Single Verse", "Lyric", [0xF3E7CF,0xC6B1A0], angle:85, cast:(0x2E2930,4,5,180), [bloom(0xCFBDAE,radius:11,strength:18,threshold:56)]),
        look("cold-harmony", "Cold Harmony", "Lyric", [0xE5EAF3,0xB2CCD8,0x8D96C3], angle:152, rim:[(0x344260,2)], [shine(0xDAE7EF,81,-7,Vec2(0.22,0.44),44)]),
        look("caption-behind", "Caption Cast", "Lyric", [0xF3D9D5,0xBA9BB3], angle:70, cast:(0x2D2339,7,3,225), [repeatEdge(2,5,95,67)]),
        look("microphone", "Microphone Amber", "Lyric", [0xF2D6A9,0xC99269,0x794F4A], angle:110, rim:[(0x4A3436,1.8)], [shine(0xFFE1A6,58,36,Vec2(0.68,0.53),63),bloom(0xC88F75,radius:17,strength:19,threshold:63)]),
        look("airy-vocal", "Airy Vocal", "Lyric", [0xD4EEDE,0xA5BBAB], radial:true, cast:(0x203331,6,10,155), [lamp(0x9FC4AC,radius:14,gain:0.46,threshold:62)]),
        look("tape-lyrics", "Tape Lyric Line", "Lyric", [0xEDDBC7,0xBCAAA4], angle:105, rim:[(0x3E3034,1.2)], [tube(31,35,0),split(2.3,0)]),
        look("close-caption", "Warm Close Caption", "Lyric", [0xE6BB98,0xB27358], angle:93, rim:[(0x412D2F,2.1)], [inkPass(0x4B343A,0xA86F56,0xF0CAA3,pitch:3,offset:0.8,amount:41)]),
        look("submerged-vocal", "Submerged Vocal", "Lyric", [0xACD4D1,0x72929D,0x4F688F], radial:true, cast:(0x243348,5,6,180), [ripple(3.4,91,79,28),bloom(0x9BC5CC,radius:15,strength:16,threshold:51)]),
        look("whisper-shadow", "Whisper Shadow", "Lyric", [0xDBCFD2,0xA897AB], angle:55, cast:(0x31243C,10,13,169), [echo(13,105,32,1)]),
        look("duet-ink", "Duet Ink", "Lyric", [0xF5DFCD,0xE8ADAA,0xAA86AB,0x79689C], angle:27, rim:[(0x4A3C55,2.2)], [shine(0xFDE5DD,70,69,Vec2(0.56,0.45),59)]),
        look("side-stage", "Side Stage Lyric", "Lyric", [0xD8E6D3,0xA7BDB1,0x617B78], angle:121, inner:(0x3C5653,1.4,2), [shine(0xF2F0D7,46,-43,Vec2(0.19,0.64),62),exposure(0.12,gamma:0.96)])
    ]
}
