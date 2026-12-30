-- Writes each line of stdin back to stdout, with its length in front: "<length> <line>".
for line in io.stdin:lines() do
	io.stdout:write(#line, " ", line, "\n")
	io.stdout:flush()
end
