all:
	stow --verbose --target=$$HOME --restow */

delete:
	stow --verbose --target=$$HOME --delete */

backup:
	brew bundle dump --no-vscode --no-go --force --file=~/dotfiles/Brewfile
	git diff

