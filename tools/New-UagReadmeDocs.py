#!/usr/bin/env python3
"""Builds Getting-Started.docx and Getting-Started.pdf from GETTING-STARTED.md,
the full guide (the short README.md stays Markdown only), under package/
where this folder exists and at the root of the tree elsewhere.

First the parameter reference of the guide is refreshed in place: the
PARAMETERS page of the script's -Help, read from the script itself, lands
as a table between the parameters markers of GETTING-STARTED.md. Then the
Word document is built on pandoc's own default reference document,
written into the working folder at build time (pandoc
--print-default-data-file reference.docx): the guide is
unbranded, so no template, font, logo or color of a company is kept in
the repository. The result is adjusted
after pandoc: US Letter with its margins and a footer carrying the page
number, one generic font (Arial; Consolas for code), headings and title
in near-black, every table with thin gray borders, a light gray header
row and widths computed from its text, a table of contents with real
page numbers (two renderings: the first finds the page of every heading,
the second carries the numbers), a page break after the contents when
they fit the title page, a light shading behind code blocks, and the
document properties naming the tool, never a person. LibreOffice renders
the PDF.
The build fails when a line of a code block is wider than the page (a
command cut at the margin is copied broken), before the rendering by the
width of the text and after it by reading every code line back from the PDF.
Development tool: the package ships the results, never this script.

Usage: python3 tools/New-UagReadmeDocs.py [--soffice <command>] [--pwsh <command>] [--keep]
Needs pandoc 3, LibreOffice (soffice) and Poppler's pdftotext on the path.
"""
import argparse
import html
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# The guide sits under package/ where this folder exists, and at the root of the tree elsewhere
# (0.11.21: a download of the repository has the layout of the package).
DOCS = os.path.join(ROOT, 'package') if os.path.isfile(os.path.join(ROOT, 'package', 'GETTING-STARTED.md')) else ROOT
GUIDE = os.path.join(DOCS, 'GETTING-STARTED.md')
OUT_DOCX = os.path.join(DOCS, 'Getting-Started.docx')
OUT_PDF = os.path.join(DOCS, 'Getting-Started.pdf')
SCRIPT = os.path.join(ROOT, 'UAG-Automated-Deploy.ps1')
TITLE = 'Getting Started with the UAG Automated Deployment Tool'
# The title page: one author and three contributors.
AUTHORS = ['Author: Dean Flaming', 'Contributors: Nguyen Kim, Chad Ingram and Graeme Gordon']
MARGIN_SIDE = 864                        # 0.6 inch, in twips
MARGIN_TOP = 1008                        # 0.7 inch
TEXT_WIDTH = 12240 - 2 * MARGIN_SIDE     # US Letter minus the side margins, in twips
TOC_TAB = TEXT_WIDTH - 72                # the right tab of the contents entries
FONT = 'Arial'                           # generic, on every system (metric twin on Linux: Liberation Sans)
MONO = 'Consolas'
INK = '1F1F1F'                           # near-black for headings and the title
RULE = 'A6A6A6'                          # table borders
BAND = 'EDEDED'                          # the header row of a table
PROPS_NAME = 'UAG-Automated-Deploy'      # creator and last editor in the document properties
FOOTER_RID = 'rIdUagFooter1'
CODE_SIZE = 17                           # code blocks, in half points (8.5 points)
CODE_INDENT = 144                        # their indent on both sides, in twips
LIST_INDENT = 720                        # one list level of pandoc, in twips
CODE_ADVANCE = 0.603                     # the width of one character per point of size, of the widest font a
                                         # computer without Consolas (0.55) takes for it (DejaVu Sans Mono)


def run(cmd, **kw):
    r = subprocess.run(cmd, capture_output=True, text=True, **kw)
    if r.returncode != 0:
        raise SystemExit(f"{cmd[0]} failed ({r.returncode}):\n{r.stdout}\n{r.stderr}")
    return r.stdout


def script_version():
    text = open(SCRIPT, encoding='utf-8-sig').read()
    m = re.search(r"(?m)^\$script:Version\s*=\s*'([^']+)'", text)
    if not m:
        raise SystemExit('the version line was not found in UAG-Automated-Deploy.ps1')
    return m.group(1)


def script_date(version):
    """The date of the version, from the 'Version <n> (<date>)' line of the
    script's notes; empty when the script names none."""
    text = open(SCRIPT, encoding='utf-8-sig').read()
    m = re.search(r'Version\s+%s\s+\((\d{4}-\d{2}-\d{2})\)' % re.escape(version), text)
    return m.group(1) if m else ''


def help_parameters(pwsh):
    """The PARAMETERS page of -Help as (name, description) pairs: a name sits
    at column 2, its description from column 22 of the same line or on the
    following lines when the name is 20 characters or longer. A name is one
    or more -Word entries joined by a comma, with at most one <placeholder>;
    a name of 19 characters is followed by one space only, so the name is
    matched by its form and never by the width of the gap."""
    out = subprocess.run(pwsh + ['-NoLogo', '-NoProfile', '-File', SCRIPT, '-Help'], capture_output=True, text=True)
    lines = out.stdout.split('\n')
    start = next(i for i, l in enumerate(lines) if l.strip() == 'PARAMETERS')
    end = next(i for i, l in enumerate(lines) if i > start and l.strip() == 'EXAMPLES')
    entries = []
    for l in lines[start + 2:end]:
        if l.startswith('  -'):
            # The name by its form, then the description when it fits on the
            # same line; a long name stands alone.
            m = re.match(r'^  (-\w+(?:, -\w+)*(?: <[^>]+>)?)\s*(.*?)\s*$', l)
            if not m:
                raise SystemExit(f'a PARAMETERS line of -Help has no parameter name: {l!r}')
            entries.append([m.group(1), m.group(2).strip()])
        elif l.startswith(' ' * 22) and entries:
            entries[-1][1] = (entries[-1][1] + ' ' + l.strip()).strip()
    if not entries:
        raise SystemExit('no parameters read from -Help')
    return entries


def refresh_parameter_table(pwsh):
    """The table between the parameters markers of the guide, rewritten in
    place from -Help, so the Markdown and the documents built from it agree
    with the script."""
    text = open(GUIDE, encoding='utf-8').read()
    begin, end = '<!-- parameters:begin -->', '<!-- parameters:end -->'
    if begin not in text or end not in text:
        raise SystemExit('the parameters markers are missing from GETTING-STARTED.md')
    rows = ['| Parameter | Meaning |', '|---|---|']
    for name, desc in help_parameters(pwsh):
        # A pipe inside the parameter name (-TailOrder <Seq|Finish>) would split the row: the code span is
        # closed around an escaped pipe, which GitHub and pandoc both render as a plain '|'.
        cell = '`' + "`\\|`".join(name.split('|')) + '`'
        # In the description: a bare <placeholder> is an HTML tag to a Markdown reader and vanishes, and
        # pandoc's smart typography turns '--' into a dash and '...' into an ellipsis, so '--overwrite'
        # could not be copied from the Word and PDF forms. Each is escaped; GitHub prints the same text.
        d = desc.replace('|', '\\|').replace('<', '\\<')
        d = re.sub(r'(?<![\w-])--(?=\w)', r'\\-\\-', d).replace('...', '\\.\\.\\.')
        rows.append(f"| {cell} | {d} |")
    head, rest = text.split(begin, 1)
    _, tail = rest.split(end, 1)
    new = head + begin + '\n' + '\n'.join(rows) + '\n\n' + end + tail
    if new != text:
        open(GUIDE, 'w', encoding='utf-8').write(new)
    return len(rows) - 2


def markdown_body():
    """The guide without its first-level title: the document title replaces it."""
    lines = open(GUIDE, encoding='utf-8').read().split('\n')
    if lines and lines[0].startswith('# '):
        lines = lines[1:]
        while lines and not lines[0].strip():
            lines = lines[1:]
    return '\n'.join(lines)


def plain(xml_fragment):
    """The visible text of a run sequence."""
    return html.unescape(''.join(re.findall(r'<w:t(?: [^>]*)?>([^<]*)</w:t>', xml_fragment)))


def reference_doc(work):
    """pandoc's own default reference document, written into the working
    folder: nothing branded is kept in the repository (0.11.10)."""
    path = os.path.join(work, 'reference.docx')
    r = subprocess.run(['pandoc', '-o', path, '--print-default-data-file', 'reference.docx'], capture_output=True)
    if r.returncode != 0 or not os.path.exists(path) or os.path.getsize(path) == 0:
        raise SystemExit('pandoc wrote no default reference document: ' + r.stderr.decode('utf-8', 'replace'))
    return path


def letter(doc):
    """US Letter, the margins and the footer with the page number, in the one
    section of the document (pandoc writes an empty sectPr)."""
    sect = (f'<w:sectPr><w:footerReference w:type="default" r:id="{FOOTER_RID}"/>'
            '<w:pgSz w:w="12240" w:h="15840" w:code="1"/>'
            f'<w:pgMar w:top="{MARGIN_TOP}" w:right="{MARGIN_SIDE}" w:bottom="{MARGIN_TOP}" w:left="{MARGIN_SIDE}" '
            'w:header="576" w:footer="576" w:gutter="0"/></w:sectPr>')
    new, n = re.subn(r'<w:sectPr\s*/>|<w:sectPr\b[^>]*>.*?</w:sectPr>(?=</w:body>)', sect, doc, count=1, flags=re.S)
    if n == 0:
        new = doc.replace('</w:body>', sect + '</w:body>', 1)
    return new


FOOTER_XML = ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
              '<w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" '
              'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
              '<w:p><w:pPr><w:pStyle w:val="Footer"/><w:jc w:val="center"/></w:pPr>'
              '<w:r><w:t xml:space="preserve">Page </w:t></w:r>'
              '<w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve"> PAGE </w:instrText></w:r>'
              '<w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>1</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r>'
              '</w:p></w:ftr>')


def core_props(xml):
    """The document properties name the tool, never a person: pandoc writes
    the authors of the title page as the creator."""
    xml = re.sub(r'<dc:creator>.*?</dc:creator>|<dc:creator\s*/>', f'<dc:creator>{PROPS_NAME}</dc:creator>', xml, flags=re.S)
    xml = re.sub(r'<cp:lastModifiedBy>.*?</cp:lastModifiedBy>|<cp:lastModifiedBy\s*/>', '', xml, flags=re.S)
    return xml.replace('</cp:coreProperties>', f'<cp:lastModifiedBy>{PROPS_NAME}</cp:lastModifiedBy></cp:coreProperties>')


def format_tables(doc):
    """Thin gray borders, computed column widths, a light header row, header
    and body paragraph styles."""
    def one(m):
        tbl = m.group(0)
        rows = re.findall(r'<w:tr>.*?</w:tr>|<w:tr [^>]*>.*?</w:tr>', tbl, re.S)
        cells_per_row = [re.findall(r'<w:tc>.*?</w:tc>', r, re.S) for r in rows]
        ncol = max(len(c) for c in cells_per_row)
        # A column's weight: its longest cell, capped, with a floor, so a
        # two-word column stays narrow and a sentence column takes the rest.
        weights = []
        for c in range(ncol):
            lengths = [len(plain(cells[c])) for cells in cells_per_row if c < len(cells)]
            # The floor also follows the longest unbreakable word of the column, so a parameter name or
            # a mode name is not broken in the middle (the PDF's fixed-width font is wider than Word's).
            tok = max((len(w) for cells in cells_per_row if c < len(cells) for w in plain(cells[c]).split()), default=0)
            weights.append(min(max(max(lengths), int(tok * 1.1), 16), 70))
        total = sum(weights)
        widths = [int(TEXT_WIDTH * w / total) for w in weights]
        widths[-1] += TEXT_WIDTH - sum(widths)
        grid = '<w:tblGrid>' + ''.join(f'<w:gridCol w:w="{w}"/>' for w in widths) + '</w:tblGrid>'
        border = f'w:val="single" w:sz="4" w:space="0" w:color="{RULE}"'
        tblpr = ('<w:tblPr><w:tblStyle w:val="Table"/>'
                 f'<w:tblW w:w="{TEXT_WIDTH}" w:type="dxa"/>'
                 f'<w:tblBorders><w:top {border}/><w:left {border}/><w:bottom {border}/><w:right {border}/>'
                 f'<w:insideH {border}/><w:insideV {border}/></w:tblBorders>'
                 '<w:tblCellMar><w:left w:w="72" w:type="dxa"/><w:right w:w="72" w:type="dxa"/></w:tblCellMar>'
                 '<w:tblLook w:val="0420" w:firstRow="1" w:lastRow="0" w:firstColumn="0" w:lastColumn="0" w:noHBand="0" w:noVBand="1"/>'
                 '</w:tblPr>')
        out_rows = []
        for ri, (row, cells) in enumerate(zip(rows, cells_per_row)):
            style = 'TableHeader' if ri == 0 else 'TableText'
            new_cells = []
            for ci, cell in enumerate(cells):
                w = widths[ci] if ci < len(widths) else widths[-1]
                shade = f'<w:shd w:val="clear" w:color="auto" w:fill="{BAND}"/>' if ri == 0 else ''
                tcpr = f'<w:tcPr><w:tcW w:w="{w}" w:type="dxa"/>{shade}</w:tcPr>'
                cell = re.sub(r'<w:tcPr\s*/>|<w:tcPr>.*?</w:tcPr>', tcpr, cell, count=1, flags=re.S)
                if '<w:tcPr>' not in cell:
                    cell = cell.replace('<w:tc>', '<w:tc>' + tcpr, 1)
                cell = re.sub(r'<w:pStyle w:val="[^"]+"\s*/>', f'<w:pStyle w:val="{style}"/>', cell)
                cell = cell.replace('<w:p><w:r>', f'<w:p><w:pPr><w:pStyle w:val="{style}"/></w:pPr><w:r>')
                # Code inside a cell a little smaller (7.5 points), so long names fit their column.
                cell = re.sub(r'(<w:rStyle w:val="VerbatimChar"\s*/>)', r'\1<w:sz w:val="15"/><w:szCs w:val="15"/>', cell)
                if ri == 0:
                    # The header row: bold text on the light gray band.
                    cell = re.sub(r'<w:r>(<w:rPr>.*?</w:rPr>)?', '<w:r><w:rPr><w:b/></w:rPr>', cell)
                new_cells.append(cell)
            trpr = '<w:trPr><w:cantSplit/><w:tblHeader/></w:trPr>' if ri == 0 else '<w:trPr><w:cantSplit/></w:trPr>'
            out_rows.append('<w:tr>' + trpr + ''.join(new_cells) + '</w:tr>')
        return '<w:tbl>' + tblpr + grid + ''.join(out_rows) + '</w:tbl>'
    # A thin empty paragraph after each table: the text below no longer touches the last row.
    gap = '<w:p><w:pPr><w:spacing w:before="0" w:after="0" w:line="120" w:lineRule="exact"/></w:pPr></w:p>'
    return re.sub(r'<w:tbl>.*?</w:tbl>', lambda m: one(m) + gap, doc, flags=re.S)


def fix_lists(doc):
    """numPr after pStyle (the schema order; LibreOffice drops a list whose
    numPr comes first), and pandoc's Compact and FirstParagraph on Body
    Text."""
    # Inside one <w:pPr> only (0.11.22): a pattern running past its end would move the style of a later paragraph.
    doc = re.sub(r'<w:pPr>(<w:numPr>(?:(?!</w:pPr>).)*?</w:numPr>)(<w:pStyle w:val="[^"]+"\s*/>)', r'<w:pPr>\2\1', doc, flags=re.S)
    doc = re.sub(r'<w:pStyle w:val="(Compact|FirstParagraph)"\s*/>', '<w:pStyle w:val="BodyText"/>', doc)
    return doc


def code_capacity(ppr):
    """The characters one line of a code block holds, from the paragraph
    properties of the block: a block inside a list item starts further right."""
    level = re.search(r'<w:ilvl w:val="(\d+)"', ppr)
    left = LIST_INDENT * (int(level.group(1)) + 1) if level else CODE_INDENT
    return int((TEXT_WIDTH - left - CODE_INDENT) / 20 / (CODE_SIZE / 2 * CODE_ADVANCE))


def size_code_blocks(doc):
    """The size of a code block on each of its runs (0.11.22): pandoc sets the
    character style of inline code on them, whose larger size wins over the
    size of the paragraph style, and the longest commands were cut at the
    margin. Returns the document and the lines still wider than the page."""
    wide = []

    def one(m):
        ppr, body = m.group(1), m.group(2)
        room = code_capacity(ppr)
        text = html.unescape(''.join(t if t else '\n' for t in re.findall(r'<w:t(?: [^>]*)?>([^<]*)</w:t>|<w:br\s*/>', body)))
        wide.extend((len(l), room, l) for l in text.split('\n') if len(l) > room)
        body = re.sub(r'(<w:rStyle w:val="VerbatimChar"\s*/>)', rf'\1<w:sz w:val="{CODE_SIZE}"/><w:szCs w:val="{CODE_SIZE}"/>', body)
        return f'<w:p><w:pPr>{ppr}</w:pPr>{body}</w:p>'
    doc = re.sub(r'<w:p><w:pPr>((?:(?!</w:pPr>).)*?<w:pStyle w:val="SourceCode"\s*/>(?:(?!</w:pPr>).)*?)</w:pPr>(.*?)</w:p>', one, doc, flags=re.S)
    return doc, wide


def code_lines(markdown):
    """Every line inside a fenced code block of the guide."""
    lines, inside = [], False
    for l in markdown.split('\n'):
        if l.lstrip().startswith('```'):
            inside = not inside
        elif inside and l.strip():
            lines.append(l.strip())
    return lines


def cut_code_lines(pdf, markdown):
    """The code lines which do not stand whole on one line of the rendering
    (blanks aside, since the text of a PDF keeps no exact spacing)."""
    text = run(['pdftotext', '-layout', pdf, '-'])
    have = {re.sub(r'\s+', '', l) for l in text.replace('\f', '\n').split('\n')}
    return [l for l in code_lines(markdown) if re.sub(r'\s+', '', l) not in have]


def bookmark_headings(doc):
    """A bookmark on every heading 1 and 2 (pandoc writes none); returns the
    document and the list of (level, text, bookmark name)."""
    headings = []
    counter = [9000]

    def one(m):
        level = int(m.group(1))
        inner = m.group(2)
        counter[0] += 1
        name = f'_Toc{counter[0]}'
        headings.append((level, plain(inner), name))
        return (f'<w:p><w:pPr><w:pStyle w:val="Heading{level}"/></w:pPr>'
                f'<w:bookmarkStart w:id="{counter[0]}" w:name="{name}"/>{inner}<w:bookmarkEnd w:id="{counter[0]}"/></w:p>')
    doc = re.sub(r'<w:p><w:pPr><w:pStyle w:val="Heading([12])"\s*/></w:pPr>(.*?)</w:p>', one, doc, flags=re.S)
    return doc, headings


def toc_block(headings, pages, page_break=True):
    """The contents: a real TOC field whose cached result is our entries,
    each a hyperlink to its heading with a PAGEREF carrying the page."""
    entries = []
    for i, (level, text, name) in enumerate(headings):
        page = pages.get(name, 0)
        first = '' if i else ('<w:r><w:fldChar w:fldCharType="begin"/></w:r>'
                              '<w:r><w:instrText xml:space="preserve"> TOC \\o "1-2" \\h \\z \\u </w:instrText></w:r>'
                              '<w:r><w:fldChar w:fldCharType="separate"/></w:r>')
        last = '<w:r><w:fldChar w:fldCharType="end"/></w:r>' if i == len(headings) - 1 else ''
        entries.append(
            f'<w:p><w:pPr><w:pStyle w:val="TOC{level}"/><w:tabs><w:tab w:val="right" w:leader="dot" w:pos="{TOC_TAB}"/></w:tabs></w:pPr>'
            f'{first}<w:hyperlink w:anchor="{name}" w:history="1">'
            f'<w:r><w:t xml:space="preserve">{html.escape(text)}</w:t></w:r><w:r><w:tab/></w:r>'
            f'<w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve"> PAGEREF {name} \\h </w:instrText></w:r>'
            f'<w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>{page}</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r>'
            f'</w:hyperlink>{last}</w:p>')
    heading = '<w:p><w:pPr><w:pStyle w:val="TOCHeading"/></w:pPr><w:r><w:t>Contents</w:t></w:r></w:p>'
    # Without the page break (the contents run past the title page) a blank line parts the last entry
    # from the first paragraph of the guide.
    brk = ('<w:p><w:r><w:br w:type="page"/></w:r></w:p>' if page_break
           else '<w:p><w:pPr><w:spacing w:before="0" w:after="240"/></w:pPr></w:p>')
    return ('<w:sdt><w:sdtPr><w:docPartObj><w:docPartGallery w:val="Table of Contents"/><w:docPartUnique/></w:docPartObj></w:sdtPr>'
            '<w:sdtContent>' + heading + ''.join(entries) + '</w:sdtContent></w:sdt>' + brk)


def replace_toc(doc, block):
    return re.sub(r'<w:sdt>.*?</w:sdt>', lambda m: block, doc, count=1, flags=re.S)


def style_block(styles, style_id):
    """The whole <w:style> element of one style id, whatever the order of its
    attributes (pandoc re-serializes styles.xml in its own order)."""
    return re.search(r'<w:style\b(?=[^>]*w:styleId="%s")[^>]*>.*?</w:style>' % re.escape(style_id), styles, re.S)


def edit_style(styles, style_id, fn):
    m = style_block(styles, style_id)
    if not m:
        print(f'  [warn] style {style_id} not found; left as is', file=sys.stderr)
        return styles
    return styles[:m.start()] + fn(m.group(0)) + styles[m.end():]


def add_style(styles, style_id, xml):
    """A style the reference document lacks, added once."""
    if style_block(styles, style_id):
        return styles
    return styles.replace('</w:styles>', xml + '</w:styles>')


def neutral_look(styles):
    """One generic font and near-black text for every style of pandoc's
    reference document: its theme fonts and accent colors go (0.11.10)."""
    fonts = f'<w:rFonts w:ascii="{FONT}" w:hAnsi="{FONT}" w:cs="{FONT}" w:eastAsia="{FONT}"/>'
    styles = re.sub(r'<w:rFonts\b[^>]*Theme="[^"]*"[^>]*/>', fonts, styles)
    # The body at 10 points, spaced for a long guide.
    styles = re.sub(r'(<w:rPrDefault>\s*<w:rPr>.*?)<w:sz w:val="\d+"\s*/>(\s*)<w:szCs w:val="\d+"\s*/>',
                    r'\1<w:sz w:val="20"/>\2<w:szCs w:val="20"/>', styles, count=1, flags=re.S)
    styles = edit_style(styles, 'Hyperlink', lambda b: re.sub(r'<w:color\b[^>]*/>', '<w:color w:val="0563C1"/>', b))
    styles = re.sub(r'<w:color\b(?=[^>]*w:themeColor=)[^>]*/>', f'<w:color w:val="{INK}"/>', styles)
    styles = edit_style(styles, 'BodyText', lambda b: re.sub(r'<w:spacing [^/]*/>', '<w:spacing w:before="60" w:after="120"/>', b, count=1))
    return styles


def fix_styles(styles):
    styles = neutral_look(styles)
    # A body style with a tab stop at 360 twips; a bullet's glyph ends before it, so the
    # text of a bulleted line started there and its following lines at the hanging indent, 0.3 inch
    # further right. The stop is cleared, and the first line reaches the hanging indent too.
    clear = '<w:tabs><w:tab w:val="clear" w:pos="360"/></w:tabs>'
    styles = edit_style(styles, 'BodyText', lambda b: b if 'w:val="clear" w:pos="360"' in b else (
                        b.replace('<w:pPr>', '<w:pPr>' + clear, 1) if '<w:pPr>' in b
                        else b.replace('</w:style>', '<w:pPr>' + clear + '</w:pPr></w:style>', 1)))
    # A heading with a numbering list pandoc does not copy.
    for h in ('Heading1', 'Heading2', 'Heading3'):
        styles = edit_style(styles, h, lambda b: re.sub(r'<w:numPr>.*?</w:numPr>', '', b, count=1, flags=re.S))
    # Contents entries sized for a guide; pandoc's reference document has no such styles.
    for lvl, ind in ((1, 0), (2, 240)):
        styles = add_style(styles, f'TOC{lvl}', f'<w:style w:type="paragraph" w:styleId="TOC{lvl}"><w:name w:val="toc {lvl}"/>'
                           '<w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:uiPriority w:val="39"/><w:unhideWhenUsed/>'
                           f'<w:pPr><w:spacing w:before="20" w:after="0"/><w:ind w:left="{ind}"/></w:pPr>'
                           '<w:rPr><w:sz w:val="20"/><w:szCs w:val="20"/></w:rPr></w:style>')
    styles = edit_style(styles, 'TOC1', lambda b: re.sub(r'<w:sz w:val="\d+"\s*/>', '<w:sz w:val="20"/>',
                        re.sub(r'<w:spacing [^/]*/>', '<w:spacing w:before="20" w:after="0" w:line="220" w:lineRule="auto"/>', b, count=1), count=1))
    styles = edit_style(styles, 'TOC2', lambda b: re.sub(r'<w:sz w:val="\d+"\s*/>', '<w:sz w:val="20"/>',
                        re.sub(r'<w:spacing [^/]*/>', '<w:spacing w:before="20" w:after="0" w:line="220" w:lineRule="auto"/>', b, count=1), count=1))
    styles = edit_style(styles, 'TOCHeading', lambda b: re.sub(r'<w:szCs w:val="\d+"\s*/>', '<w:szCs w:val="36"/>',
                        re.sub(r'<w:sz w:val="\d+"\s*/>', '<w:sz w:val="36"/>',
                        re.sub(r'<w:spacing [^/]*/>', '<w:spacing w:before="120" w:after="80" w:line="216" w:lineRule="auto"/>', b, count=1), count=1), count=1))
    # The title in two lines at most: 23 points, and a right indent of the title removed.
    styles = edit_style(styles, 'Title', lambda b: re.sub(r'<w:ind w:right="\d+"\s*/>', '',
                        re.sub(r'<w:szCs w:val="\d+"\s*/>', '<w:szCs w:val="46"/>',
                        re.sub(r'<w:sz w:val="\d+"\s*/>', '<w:sz w:val="46"/>', b, count=1), count=1), count=1))
    # pandoc's Author paragraphs: one line per author, readable, in dark gray.
    styles = edit_style(styles, 'Author', lambda b: re.sub(r'</w:style>$', '<w:rPr><w:color w:val="404040"/><w:sz w:val="22"/><w:szCs w:val="22"/></w:rPr></w:style>', b)
                        if '<w:rPr>' not in b else b)
    styles = add_style(styles, 'Author', '<w:style w:type="paragraph" w:styleId="Author"><w:name w:val="Author"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/>'
                       '<w:pPr><w:spacing w:before="40" w:after="0"/><w:jc w:val="center"/></w:pPr><w:rPr><w:color w:val="404040"/><w:sz w:val="22"/><w:szCs w:val="22"/></w:rPr></w:style>')
    # The paragraphs of a table cell, and the footer.
    for sid, name in (('TableHeader', 'Table Header'), ('TableText', 'Table Text')):
        styles = add_style(styles, sid, f'<w:style w:type="paragraph" w:customStyle="1" w:styleId="{sid}"><w:name w:val="{name}"/>'
                           '<w:basedOn w:val="Normal"/><w:pPr><w:spacing w:before="20" w:after="20" w:line="240" w:lineRule="auto"/></w:pPr>'
                           '<w:rPr><w:sz w:val="18"/><w:szCs w:val="18"/></w:rPr></w:style>')
    styles = add_style(styles, 'Footer', '<w:style w:type="paragraph" w:styleId="Footer"><w:name w:val="footer"/><w:basedOn w:val="Normal"/>'
                       '<w:pPr><w:spacing w:before="0" w:after="0"/></w:pPr><w:rPr><w:color w:val="595959"/><w:sz w:val="16"/><w:szCs w:val="16"/></w:rPr></w:style>')
    # Code blocks and inline code: pandoc names the styles Source Code and
    # Verbatim Char but adds neither to a custom reference document, so they
    # are defined here: monospace, small, the blocks shaded and kept together.
    mono = f'<w:rFonts w:ascii="{MONO}" w:hAnsi="{MONO}" w:cs="{MONO}" w:eastAsia="{MONO}"/>'
    if not style_block(styles, 'VerbatimChar'):
        styles = styles.replace('</w:styles>', '<w:style w:type="character" w:customStyle="1" w:styleId="VerbatimChar"><w:name w:val="Verbatim Char"/>'
                                '<w:rPr>' + mono + '<w:sz w:val="19"/><w:szCs w:val="19"/></w:rPr></w:style></w:styles>')
    if not style_block(styles, 'SourceCode'):
        styles = styles.replace('</w:styles>', '<w:style w:type="paragraph" w:customStyle="1" w:styleId="SourceCode"><w:name w:val="Source Code"/><w:basedOn w:val="Normal"/>'
                                f'<w:pPr><w:keepLines/><w:spacing w:before="60" w:after="120" w:line="240" w:lineRule="auto"/><w:ind w:left="{CODE_INDENT}" w:right="{CODE_INDENT}"/>'
                                '<w:shd w:val="clear" w:color="auto" w:fill="F3F3F3"/></w:pPr>'
                                '<w:rPr>' + mono + f'<w:sz w:val="{CODE_SIZE}"/><w:szCs w:val="{CODE_SIZE}"/></w:rPr></w:style></w:styles>')
    return styles


def rewrite(src, dst, document, styles=None):
    """The document with its new body and styles, the footer part with its
    relationship and content type, and the document properties."""
    with zipfile.ZipFile(src) as zin, zipfile.ZipFile(dst, 'w', zipfile.ZIP_DEFLATED) as zout:
        for item in zin.infolist():
            data = zin.read(item.filename)
            if item.filename == 'word/document.xml':
                data = document.encode('utf-8')
            elif item.filename == 'word/styles.xml' and styles is not None:
                data = styles.encode('utf-8')
            elif item.filename == 'word/_rels/document.xml.rels':
                rels = data.decode('utf-8')
                if FOOTER_RID not in rels:
                    rels = rels.replace('</Relationships>', '<Relationship Id="%s" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" '
                                        'Target="footer1.xml"/></Relationships>' % FOOTER_RID)
                data = rels.encode('utf-8')
            elif item.filename == '[Content_Types].xml':
                types = data.decode('utf-8')
                if '/word/footer1.xml' not in types:
                    types = types.replace('</Types>', '<Override PartName="/word/footer1.xml" '
                                          'ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/></Types>')
                data = types.encode('utf-8')
            elif item.filename == 'docProps/core.xml':
                data = core_props(data.decode('utf-8')).encode('utf-8')
            elif item.filename == 'word/footer1.xml':
                continue
            zout.writestr(item, data)
        zout.writestr('word/footer1.xml', FOOTER_XML)


def to_pdf(soffice, docx, outdir):
    run(soffice + ['--headless', '--convert-to', 'pdf', '--outdir', outdir, docx])
    pdf = os.path.join(outdir, os.path.splitext(os.path.basename(docx))[0] + '.pdf')
    if not os.path.exists(pdf):
        raise SystemExit(f'LibreOffice wrote no PDF for {docx}')
    return pdf


def contents_spills(pdf):
    """True when a contents line (dot leaders and a number) sits on page 2:
    the body then follows the contents instead of a near-empty page."""
    text = run(['pdftotext', '-layout', '-f', '2', '-l', '2', pdf, '-'])
    return re.search(r'\.{4,}\s*\d+\s*$', text, re.M) is not None


def heading_pages(pdf, headings):
    """The page of every heading in the rendering: a heading stands on its
    own line, or on two consecutive lines when it wraps. The title page and
    every contents line (dot leaders and a number) are left out, since they
    name every heading."""
    text = run(['pdftotext', '-layout', pdf, '-'])
    pages = text.split('\f')
    found = {}
    body = []
    for n, page in enumerate(pages, start=1):
        if n == 1:
            continue
        # Compared with every blank removed: the PDF text sets a blank where a code span meets plain text
        # in a heading ('( -InPlace)'), and a wrapped heading loses the blank at its break.
        lines = [re.sub(r'\s+', '', l) for l in page.split('\n') if not re.search(r'\.{4,}\s*\d+\s*$', l)]
        pairs = [a + b for a, b in zip(lines, lines[1:])]
        body.append((n, set(lines) | set(pairs)))
    for level, heading, name in headings:
        key = re.sub(r'\s+', '', heading)
        for n, candidates in body:
            if key in candidates:
                found[name] = n
                break
        else:
            print(f'  [warn] heading not found in the rendering: {heading}', file=sys.stderr)
    return found


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--soffice', default='soffice', help='the LibreOffice command (a path or a wrapper); default soffice')
    ap.add_argument('--keep', action='store_true', help='keep the working folder and print its path')
    ap.add_argument('--pwsh', default='pwsh', help='the PowerShell 7 command, for the -Help read; default pwsh')
    args = ap.parse_args()
    for tool in ('pandoc', 'pdftotext'):
        if not shutil.which(tool):
            raise SystemExit(f'{tool} is not on the path')
    soffice = args.soffice.split()
    version = script_version()
    date = script_date(version)
    params = refresh_parameter_table(args.pwsh.split())
    work = tempfile.mkdtemp(prefix='uag-readme-docs-')
    try:
        md = os.path.join(work, 'README.md')
        open(md, 'w', encoding='utf-8').write(markdown_body())
        raw = os.path.join(work, 'raw.docx')
        run(['pandoc', md, '-o', raw, '--from', 'markdown', '--to', 'docx', f'--reference-doc={reference_doc(work)}',
             '--shift-heading-level-by=-1', '--lua-filter=' + os.path.join(ROOT, 'tools', 'collapse-code.lua'),
             '--toc', '--toc-depth=2', '--no-highlight', '-M', f'title={TITLE}',
             '-M', f'subtitle=UAG-Automated-Deploy.ps1, version {version}' + (f' ({date})' if date else ''),
             *[a for name in AUTHORS for a in ('-M', f'author={name}')]])
        with zipfile.ZipFile(raw) as z:
            doc = z.read('word/document.xml').decode('utf-8')
            styles = z.read('word/styles.xml').decode('utf-8')
        doc = letter(doc)
        doc = format_tables(doc)
        doc = fix_lists(doc)
        doc, wide = size_code_blocks(doc)
        if wide:
            raise SystemExit('code line(s) of the guide wider than the page; shorten each:\n'
                             + '\n'.join(f'  {n} characters, {room} fit: {l}' for n, room, l in wide))
        doc, headings = bookmark_headings(doc)
        styles = fix_styles(styles)
        # Pass 1: the contents with placeholder pages, rendered to find the real ones.
        pass1 = os.path.join(work, 'pass1.docx')
        rewrite(raw, pass1, replace_toc(doc, toc_block(headings, {})), styles)
        pdf1 = to_pdf(soffice, pass1, work)
        page_break = not contents_spills(pdf1)
        if not page_break:
            # The contents run past the title page: the body follows them; the
            # pages of the headings are read from a rendering of this layout.
            pass1b = os.path.join(work, 'pass1b.docx')
            rewrite(raw, pass1b, replace_toc(doc, toc_block(headings, {}, page_break=False)), styles)
            pdf1 = to_pdf(soffice, pass1b, work)
        pages = heading_pages(pdf1, headings)
        # Pass 2: the same document with the page numbers in place.
        final_docx = os.path.join(work, 'README.docx')
        rewrite(raw, final_docx, replace_toc(doc, toc_block(headings, pages, page_break=page_break)), styles)
        final_pdf = to_pdf(soffice, final_docx, work)
        cut = cut_code_lines(final_pdf, markdown_body())
        if cut:
            raise SystemExit('code line(s) not found whole on one line of the PDF:\n' + '\n'.join(f'  {l}' for l in cut))
        shutil.copyfile(final_docx, OUT_DOCX)
        shutil.copyfile(final_pdf, OUT_PDF)
        print(f'  Getting-Started.docx and Getting-Started.pdf written to {DOCS} (version {version}, '
              f'{len(headings)} headings, {len(pages)} with a page number, {params} parameters in the reference)')
        if args.keep:
            print(f'  working folder kept: {work}')
    finally:
        if not args.keep:
            shutil.rmtree(work, ignore_errors=True)


if __name__ == '__main__':
    main()
