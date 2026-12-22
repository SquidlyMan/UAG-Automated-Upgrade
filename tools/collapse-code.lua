-- Pandoc filter of tools/New-UagReadmeDocs.py. A code span written across two
-- lines of a list item keeps the item's indent as spaces inside the span in
-- the Word and PDF forms ("window   (pid 4120)"); GitHub collapses them. Every
-- run of white space inside an inline code span becomes one space.
function Code(el)
  el.text = el.text:gsub('%s+', ' ')
  return el
end
