# このシェルをマローネに切り替え、口調とスタイルも合わせる。
export AIVIS_SPEAKER="マローネ"
export TTS_CHARACTER_SHEET="$HOME/dotfiles/tts/marona.md"
export AIVIS_STYLE_MAP="info=いつもの,にこにこ,うれしい,やさしい,おどろき,まっすぐ;confirm=いつもの,にこにこ,やさしい,おどろき;important=まっすぐ,むすっ,やさしい;error=しょんぼり,まっすぐ,やさしい"
# 別の話者の抑揚やテンポを引き継がない。
unset AIVIS_INTONATION_MAP AIVIS_TEMPO_DYNAMICS
