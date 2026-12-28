package admin

// Windows abbreviations from Go 1.27.3, src/time/zoneinfo_abbrs_windows.go.
// Copyright 2009 The Go Authors.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are
// met:
//
//    * Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//    * Redistributions in binary form must reproduce the above
// copyright notice, this list of conditions and the following disclaimer
// in the documentation and/or other materials provided with the
// distribution.
//    * Neither the name of Google LLC nor the names of its
// contributors may be used to endorse or promote products derived from
// this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
// "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
// LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
// A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

@(private)
windows_abbreviation :: proc(name: string) -> (std, dst: string, ok: bool) {
	switch name {
	case "Egypt Standard Time": return "EET", "EEST", true
	case "Morocco Standard Time": return "+00", "+01", true
	case "South Africa Standard Time": return "SAST", "SAST", true
	case "South Sudan Standard Time": return "CAT", "CAT", true
	case "Sudan Standard Time": return "CAT", "CAT", true
	case "W. Central Africa Standard Time": return "WAT", "WAT", true
	case "E. Africa Standard Time": return "EAT", "EAT", true
	case "Sao Tome Standard Time": return "GMT", "GMT", true
	case "Libya Standard Time": return "EET", "EET", true
	case "Namibia Standard Time": return "CAT", "CAT", true
	case "Aleutian Standard Time": return "HST", "HDT", true
	case "Alaskan Standard Time": return "AKST", "AKDT", true
	case "Tocantins Standard Time": return "-03", "-03", true
	case "Paraguay Standard Time": return "-04", "-03", true
	case "Bahia Standard Time": return "-03", "-03", true
	case "SA Pacific Standard Time": return "-05", "-05", true
	case "Argentina Standard Time": return "-03", "-03", true
	case "Eastern Standard Time (Mexico)": return "EST", "EST", true
	case "Venezuela Standard Time": return "-04", "-04", true
	case "SA Eastern Standard Time": return "-03", "-03", true
	case "Central Standard Time": return "CST", "CDT", true
	case "Central Brazilian Standard Time": return "-04", "-04", true
	case "Mountain Standard Time": return "MST", "MDT", true
	case "Greenland Standard Time": return "-02", "-01", true
	case "Turks And Caicos Standard Time": return "EST", "EDT", true
	case "Central America Standard Time": return "CST", "CST", true
	case "Atlantic Standard Time": return "AST", "ADT", true
	case "Cuba Standard Time": return "CST", "CDT", true
	case "US Eastern Standard Time": return "EST", "EDT", true
	case "SA Western Standard Time": return "-04", "-04", true
	case "Pacific Standard Time": return "PST", "PDT", true
	case "Mountain Standard Time (Mexico)": return "MST", "MST", true
	case "Central Standard Time (Mexico)": return "CST", "CST", true
	case "Saint Pierre Standard Time": return "-03", "-02", true
	case "Montevideo Standard Time": return "-03", "-03", true
	case "Eastern Standard Time": return "EST", "EDT", true
	case "US Mountain Standard Time": return "MST", "MST", true
	case "Haiti Standard Time": return "EST", "EDT", true
	case "Magallanes Standard Time": return "-03", "-03", true
	case "Canada Central Standard Time": return "CST", "CST", true
	case "Pacific SA Standard Time": return "-04", "-03", true
	case "E. South America Standard Time": return "-03", "-03", true
	case "Newfoundland Standard Time": return "NST", "NDT", true
	case "Pacific Standard Time (Mexico)": return "PST", "PDT", true
	case "Yukon Standard Time": return "MST", "MST", true
	case "Jordan Standard Time": return "+03", "+03", true
	case "Arabic Standard Time": return "+03", "+03", true
	case "Azerbaijan Standard Time": return "+04", "+04", true
	case "SE Asia Standard Time": return "+07", "+07", true
	case "Altai Standard Time": return "+07", "+07", true
	case "Middle East Standard Time": return "EET", "EEST", true
	case "Central Asia Standard Time": return "+06", "+06", true
	case "India Standard Time": return "IST", "IST", true
	case "Transbaikal Standard Time": return "+09", "+09", true
	case "Sri Lanka Standard Time": return "+0530", "+0530", true
	case "Syria Standard Time": return "+03", "+03", true
	case "Bangladesh Standard Time": return "+06", "+06", true
	case "Arabian Standard Time": return "+04", "+04", true
	case "West Bank Standard Time": return "EET", "EEST", true
	case "W. Mongolia Standard Time": return "+07", "+07", true
	case "North Asia East Standard Time": return "+08", "+08", true
	case "Israel Standard Time": return "IST", "IDT", true
	case "Afghanistan Standard Time": return "+0430", "+0430", true
	case "Russia Time Zone 11": return "+12", "+12", true
	case "Pakistan Standard Time": return "PKT", "PKT", true
	case "Nepal Standard Time": return "+0545", "+0545", true
	case "North Asia Standard Time": return "+07", "+07", true
	case "Magadan Standard Time": return "+11", "+11", true
	case "N. Central Asia Standard Time": return "+07", "+07", true
	case "Omsk Standard Time": return "+06", "+06", true
	case "North Korea Standard Time": return "KST", "KST", true
	case "Qyzylorda Standard Time": return "+05", "+05", true
	case "Myanmar Standard Time": return "+0630", "+0630", true
	case "Arab Standard Time": return "+03", "+03", true
	case "Sakhalin Standard Time": return "+11", "+11", true
	case "Korea Standard Time": return "KST", "KST", true
	case "China Standard Time": return "CST", "CST", true
	case "Singapore Standard Time": return "+08", "+08", true
	case "Russia Time Zone 10": return "+11", "+11", true
	case "Taipei Standard Time": return "CST", "CST", true
	case "West Asia Standard Time": return "+05", "+05", true
	case "Georgian Standard Time": return "+04", "+04", true
	case "Iran Standard Time": return "+0330", "+0330", true
	case "Tokyo Standard Time": return "JST", "JST", true
	case "Tomsk Standard Time": return "+07", "+07", true
	case "Ulaanbaatar Standard Time": return "+08", "+08", true
	case "Vladivostok Standard Time": return "+10", "+10", true
	case "Yakutsk Standard Time": return "+09", "+09", true
	case "Ekaterinburg Standard Time": return "+05", "+05", true
	case "Caucasus Standard Time": return "+04", "+04", true
	case "Azores Standard Time": return "-01", "+00", true
	case "Cape Verde Standard Time": return "-01", "-01", true
	case "Greenwich Standard Time": return "GMT", "GMT", true
	case "Cen. Australia Standard Time": return "ACST", "ACDT", true
	case "E. Australia Standard Time": return "AEST", "AEST", true
	case "AUS Central Standard Time": return "ACST", "ACST", true
	case "Aus Central W. Standard Time": return "+0845", "+0845", true
	case "Tasmania Standard Time": return "AEST", "AEDT", true
	case "Lord Howe Standard Time": return "+1030", "+11", true
	case "W. Australia Standard Time": return "AWST", "AWST", true
	case "AUS Eastern Standard Time": return "AEST", "AEDT", true
	case "UTC-11": return "-11", "-11", true
	case "Dateline Standard Time": return "-12", "-12", true
	case "UTC-02": return "-02", "-02", true
	case "UTC-08": return "-08", "-08", true
	case "UTC-09": return "-09", "-09", true
	case "UTC+12": return "+12", "+12", true
	case "UTC+13": return "+13", "+13", true
	case "UTC": return "UTC", "UTC", true
	case "Astrakhan Standard Time": return "+04", "+04", true
	case "W. Europe Standard Time": return "CET", "CEST", true
	case "GTB Standard Time": return "EET", "EEST", true
	case "Central Europe Standard Time": return "CET", "CEST", true
	case "E. Europe Standard Time": return "EET", "EEST", true
	case "Turkey Standard Time": return "+03", "+03", true
	case "Kaliningrad Standard Time": return "EET", "EET", true
	case "FLE Standard Time": return "EET", "EEST", true
	case "GMT Standard Time": return "GMT", "BST", true
	case "Belarus Standard Time": return "+03", "+03", true
	case "Russian Standard Time": return "MSK", "MSK", true
	case "Romance Standard Time": return "CET", "CEST", true
	case "Russia Time Zone 3": return "+04", "+04", true
	case "Saratov Standard Time": return "+04", "+04", true
	case "Volgograd Standard Time": return "MSK", "MSK", true
	case "Central European Standard Time": return "CET", "CEST", true
	case "Mauritius Standard Time": return "+04", "+04", true
	case "Samoa Standard Time": return "+13", "+13", true
	case "New Zealand Standard Time": return "NZST", "NZDT", true
	case "Bougainville Standard Time": return "+11", "+11", true
	case "Chatham Islands Standard Time": return "+1245", "+1345", true
	case "Easter Island Standard Time": return "-06", "-05", true
	case "Fiji Standard Time": return "+12", "+12", true
	case "Central Pacific Standard Time": return "+11", "+11", true
	case "Hawaiian Standard Time": return "HST", "HST", true
	case "Line Islands Standard Time": return "+14", "+14", true
	case "Marquesas Standard Time": return "-0930", "-0930", true
	case "Norfolk Standard Time": return "+11", "+12", true
	case "West Pacific Standard Time": return "+10", "+10", true
	case "Tonga Standard Time": return "+13", "+13", true
	}
	return "", "", false
}
