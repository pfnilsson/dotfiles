require("blink.cmp").setup({
	keymap = {
		preset = "default",
		["<C-j>"] = { "select_next", "fallback" },
		["<C-k>"] = { "select_prev", "fallback" },
		["<C-y>"] = { "select_and_accept", "fallback" },
		["<C-f>"] = { "show_signature", "hide_signature", "fallback" },
		["<C-n>"] = {},
		["<C-p>"] = {},
	},
	appearance = {
		nerd_font_variant = "mono",
	},
	signature = { enabled = true },
})
