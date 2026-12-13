-- DaVinci Resolve: Workspace > Scripts > Displayit
-- Opens the Displayit Mac app, which shows the QR code for your iPhone.
local app = os.getenv("HOME") .. "/Applications/Displayit.app"
local ok = os.execute('open "' .. app .. '"')
if not ok then
  print("Displayit isn't installed. Run install.sh in the Displayit folder.")
end
