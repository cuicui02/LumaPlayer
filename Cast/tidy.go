package main

import (
	"regexp"
	"strings"
	"unicode"
)

var (
	halfWidth   = strings.NewReplacer("？", "? ", "！", "! ", "，", ", ", "。", ". ", "：", ": ", "；", "; ", "（", " (", "）", ") ", "‘", "'", "’", "'")
	lookalikes  = strings.NewReplacer("领土兵", "领土兵", "国土兵", "国土兵", "本土兵", "本土兵", "土兵", "士兵", "土八蛋", "王八蛋", "成干上万", "成千上万")
	spaces      = regexp.MustCompile(` {2,}`)
	beforeMark  = regexp.MustCompile(` +([?!,.:;)])`)
	note        = regexp.MustCompile(`^[•&^*♪♫] ?(.*\pL.*?) ?[•&*♪♫]?$|^(.*\pL.*?) ?[•&♪♫]$`)
	loneL       = regexp.MustCompile(`(^|[^\pL'’])l('(?:m|ll|ve|d)\b|[^\pL'’]|$)`)
	lostI       = regexp.MustCompile(`(^|[^\pL'])(?:''|!)(m|ll|ve|d)\b`)
	illBe       = regexp.MustCompile(`\bIll `)
	speaker     = regexp.MustCompile(`^[-–—] ?["'(\[]?\pL|[^\pL\pN][-–—] ?["'(\[]?\p{Lu}`)
	joinedLatin = regexp.MustCompile(`([.?!…"')])- ?(\p{Lu})`)
	joinedHan   = regexp.MustCompile(`([^\s\-])-(\p{Han})`)
)

func east(line string) bool {
	return strings.ContainsFunc(line, func(r rune) bool {
		return unicode.In(r, unicode.Han, unicode.Hiragana, unicode.Katakana, unicode.Hangul)
	})
}

// Corrects what text recognition typically confuses in bilingual subtitles.
// The other line of a pair tells whether two people are speaking.
func tidy(text, languages string) string {
	english := strings.HasPrefix(languages, "en") || strings.HasPrefix(languages, "zh") ||
		strings.HasPrefix(languages, "ja") || strings.HasPrefix(languages, "ko")
	lines := strings.Split(text, "\n")
	speakers := 0
	for i, line := range lines {
		if east(line) {
			continue
		}
		line = halfWidth.Replace(line)
		line = beforeMark.ReplaceAllString(line, "$1")
		line = note.ReplaceAllString(line, "♪ $1$2 ♪")
		if english {
			line = lostI.ReplaceAllString(line, "${1}I'$2")
			line = loneL.ReplaceAllString(line, "${1}I$2")
			line = illBe.ReplaceAllString(line, "I'll ")
		}
		speakers = max(speakers, len(speaker.FindAllString(line, -1)))
		line = joinedLatin.ReplaceAllString(line, "$1 - $2")
		lines[i] = strings.TrimSpace(spaces.ReplaceAllString(line, " "))
	}
	for i, line := range lines {
		if !east(line) {
			continue
		}
		line = lookalikes.Replace(line)
		if speakers > 1 {
			line = dashes(line)
		}
		if strings.HasPrefix(line, "-") {
			line = joinedHan.ReplaceAllString(line, "$1 -$2")
		}
		lines[i] = line
	}
	return strings.Join(lines, "\n")
}

// A dash before a Chinese line is easily taken for the character 一.
func dashes(line string) string {
	r := []rune(line)
	if len(r) < 3 {
		return line
	}
	if strings.ContainsRune("一—–•", r[0]) {
		r[0] = '-'
	}
	if r[0] != '-' {
		return line
	}
	at, count := -1, 0
	for i := 2; i < len(r)-1; i++ {
		if r[i] == '-' {
			at = -1
			count = -1
			break
		}
		if r[i] != '一' && r[i] != '—' {
			continue
		}
		if strings.ContainsRune("？！。…?!", r[i-1]) {
			at, count = i, 1
			break
		}
		at = i
		count++
	}
	if count == 1 {
		r[at] = '-'
	}
	return string(r)
}
