# Records assets/demo.gif. Run from the repo root: vhs demo/demo.tape
Output assets/demo.gif

Set Shell zsh
Set FontSize 20
Set Width 1100
Set Height 330
Set Padding 24
Set TypingSpeed 45ms
Set Theme "Catppuccin Mocha"

Hide
Type "nvim -u demo/init.lua" Enter
Sleep 800ms
Show

Sleep 2500ms
Type "def greet(name: str, excited: bool = False) -> str:"
Sleep 300ms
Enter
Tab
Type '"""Return a '
Sleep 500ms
Ctrl+L
Sleep 700ms
Tab
Type 'mark = '
Sleep 200ms
Type 'x'
Sleep 500ms
Type '"!" if excited else "."'
Enter
Tab
Type 'return f"Hello, {name}{mark}"'
Sleep 2500ms
