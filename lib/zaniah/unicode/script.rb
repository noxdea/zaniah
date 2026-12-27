# frozen_string_literal: true

module Zaniah
  module Unicode
    # OpenType script tags of characters.
    module Script
      TAGS = %w[
        latn:Latin hani:Han kana:Hiragana kana:Katakana hang:Hangul cyrl:Cyrillic grek:Greek arab:Arabic
        hebr:Hebrew deva:Devanagari thai:Thai adlm:Adlam aghb:Caucasian_Albanian ahom:Ahom armi:Imperial_Aramaic
        armn:Armenian avst:Avestan bali:Balinese bamu:Bamum bass:Bassa_Vah batk:Batak beng:Bengali bhks:Bhaiksuki
        bopo:Bopomofo brah:Brahmi brai:Braille bugi:Buginese buhd:Buhid cakm:Chakma cans:Canadian_Aboriginal
        cari:Carian cham:Cham cher:Cherokee chrs:Chorasmian copt:Coptic cpmn:Cypro_Minoan cprt:Cypriot
        diak:Dives_Akuru dogr:Dogra dsrt:Deseret dupl:Duployan egyp:Egyptian_Hieroglyphs elba:Elbasan
        elym:Elymaic ethi:Ethiopic geor:Georgian glag:Glagolitic gong:Gunjala_Gondi gonm:Masaram_Gondi
        goth:Gothic gran:Grantha gujr:Gujarati guru:Gurmukhi hano:Hanunoo hatr:Hatran hluw:Anatolian_Hieroglyphs
        hmng:Pahawh_Hmong hmnp:Nyiakeng_Puachue_Hmong hung:Old_Hungarian ital:Old_Italic java:Javanese
        kali:Kayah_Li kawi:Kawi khar:Kharoshthi khmr:Khmer khoj:Khojki kits:Khitan_Small_Script knda:Kannada
        kthi:Kaithi lana:Tai_Tham lao:Lao lepc:Lepcha limb:Limbu lina:Linear_A linb:Linear_B lisu:Lisu
        lyci:Lycian lydi:Lydian mahj:Mahajani maka:Makasar mand:Mandaic mani:Manichaean marc:Marchen
        medf:Medefaidrin mend:Mende_Kikakui merc:Meroitic_Cursive mero:Meroitic_Hieroglyphs mlym:Malayalam
        modi:Modi mong:Mongolian mroo:Mro mtei:Meetei_Mayek mult:Multani mymr:Myanmar nagm:Nag_Mundari
        nand:Nandinagari narb:Old_North_Arabian nbat:Nabataean newa:Newa nko:Nko nshu:Nushu ogam:Ogham
        olck:Ol_Chiki orkh:Old_Turkic orya:Oriya osge:Osage osma:Osmanya ougr:Old_Uyghur palm:Palmyrene
        pauc:Pau_Cin_Hau perm:Old_Permic phag:Phags_Pa phli:Inscriptional_Pahlavi phlp:Psalter_Pahlavi
        phnx:Phoenician plrd:Miao prti:Inscriptional_Parthian rjng:Rejang rohg:Hanifi_Rohingya runr:Runic
        samr:Samaritan sarb:Old_South_Arabian saur:Saurashtra sgnw:SignWriting shaw:Shavian shrd:Sharada
        sidd:Siddham sind:Khudawadi sinh:Sinhala sogd:Sogdian sogo:Old_Sogdian sora:Sora_Sompeng soyo:Soyombo
        sund:Sundanese sylo:Syloti_Nagri syrc:Syriac tagb:Tagbanwa takr:Takri tale:Tai_Le talu:New_Tai_Lue
        taml:Tamil tang:Tangut tavt:Tai_Viet telu:Telugu tfng:Tifinagh tglg:Tagalog thaa:Thaana tibt:Tibetan
        tirh:Tirhuta tnsa:Tangsa toto:Toto ugar:Ugaritic vai:Vai vith:Vithkuqi wara:Warang_Citi wcho:Wancho
        xpeo:Old_Persian xsux:Cuneiform yezi:Yezidi yi:Yi zanb:Zanabazar_Square
      ].to_h do |entry|
        tag, name = entry.split(":")
        [Regexp.new("\\p{#{name}}"), tag.ljust(4).freeze]
      end.freeze
      private_constant :TAGS

      # Characters that many scripts share, such as digits and most marks, have none.
      def self.tag(character)
        return character.match?(/[A-Za-z]/) ? "latn" : nil if character.ascii_only?
        TAGS.each { |pattern, tag| return tag if character.match?(pattern) }
        nil
      end
    end
  end
end
