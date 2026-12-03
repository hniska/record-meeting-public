-- press.applescript PROCESS ROLE DESCRIPTION
-- Presses the first element in window 1 of PROCESS with this AX role and
-- description. SwiftUI leaves the name of a segmented tab empty and puts the
-- label in the description; "entire contents" is unreliable on SwiftUI
-- windows, so the tree is walked by hand.

on walk(el, r, d, depth)
	if depth > 14 then return missing value
	tell application "System Events"
		try
			if role of el is r and description of el is d then return el
		end try
		set kids to {}
		try
			set kids to UI elements of el
		end try
	end tell
	repeat with k in kids
		set found to my walk(k, r, d, depth + 1)
		if found is not missing value then return found
	end repeat
	return missing value
end walk

on run argv
	tell application "System Events" to set w to window 1 of process (item 1 of argv)
	set el to walk(w, item 2 of argv, item 3 of argv, 0)
	if el is missing value then error "not found: " & (item 3 of argv)
	tell application "System Events"
		-- A segmented tab switches on AXValue; AXPress is enough for a button.
		try
			set value of attribute "AXValue" of el to 1
		end try
		perform action "AXPress" of el
	end tell
end run
