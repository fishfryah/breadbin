This forth is to be an added utilty for breadbin
Along with forth is a tiny "vi" editor

Files added to breadbin:

breadbin
	opt/*
	src/bin/forth.s
	src/bin/vi.s
	Some ugly hacks to the Makefile so that
	/opt/* exist for forth, vi and adjunct files (d81 image only)


# update forth.html from forth.md
pandoc -s forth.md -o forth.html

