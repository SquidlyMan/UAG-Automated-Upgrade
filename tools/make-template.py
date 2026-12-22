# Builds the workbook template of the packaged suite: sheet UAGs with the
# thirteen columns and example rows, sheet README documenting every column.
# Development tool (needs openpyxl); the package ships the results only.
# Usage: python3 tools/make-template.py [<out.xlsx> <out.csv>]
# With no argument both files are written next to the other customer files: the folder
# package/ where it exists, else the root of the repository.
import csv, os, sys
from openpyxl import Workbook
from openpyxl.styles import Font, PatternFill, Alignment, Border, Side
from openpyxl.utils import get_column_letter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PACKAGE = os.path.join(ROOT, 'package') if os.path.isdir(os.path.join(ROOT, 'package')) else ROOT
if len(sys.argv) not in (1, 3):
    sys.exit('usage: python3 tools/make-template.py [<out.xlsx> <out.csv>]')
out_xlsx, out_csv = sys.argv[1:] or [os.path.join(PACKAGE, 'uags-template' + e) for e in ('.xlsx', '.csv')]
columns = ['Fqdn', 'Name', 'Environment', 'Port', 'IniFile', 'Enabled', 'AuthMode', 'IdpGroup', 'Order', 'Pair', 'NewName', 'VmName', 'CloneFrom']
rows = [
    # UAG1 and UAG2 sit behind one load balancer, UAG3 and UAG4 behind another:
    # block A takes one member of each pair (UAG1, UAG3), block B the other two,
    # so one member of each pair always serves.
    ['uag1-adm.example.com', 'UAG1', 'Prod', '9443', 'uag1-2609.ini', 'Y', 'JWT', '', '1', 'A', 'UAG1-2609', '', ''],
    ['uag2-adm.example.com', 'UAG2', 'Prod', '9443', 'uag2-2609.ini', 'Y', 'JWT', '', '3', 'B', 'UAG2-2609', '', ''],
    ['uag3-adm.example.com', 'UAG3', 'DR',   '9443', 'uag3-2609.ini', 'Y', 'SAML', 'corp-idp', '2', 'A', 'UAG3-2609', 'UAG3-2606', ''],
    ['uag4-adm.example.com', 'UAG4', 'DR',   '9443', 'uag4-2609.ini', 'N', 'SAML', 'corp-idp', '4', 'B', 'UAG4-2609', 'UAG4-2606', ''],
]
readme = [
    ('How to use this workbook', None),
    ('', "Edit the rows of the 'UAGs' sheet. Keep the header row (row 1) exactly as it is; the column names are the contract UAG-Automated-Deploy.ps1 reads. A .csv with the same header works without the ImportExcel module; from Excel save it as CSV UTF-8 (Comma delimited)."),
    ('Column', 'Meaning'),
    ('Fqdn', 'Required. The name (or address) of the MANAGEMENT interface, the NIC answering on port 9443: ip1 on a two- or three-NIC appliance, ip0 on a single NIC. Never the Internet-facing name and never the back-end address. Prefer the FQDN (an address forces -SkipCertificateCheck); the name must be in the appliance allowed host header list. In Cycle this is the appliance being replaced. A row is skipped only when every cell is empty; a selected row with a filled cell and an empty Fqdn is an error.'),
    ('Name', 'Required. The appliance label: the export folder, the state file and the import source are named after it. Letters, digits, dot, dash and underscore. No two rows may give one file name: uag/1 and uag_1 do, so do UAG1 and uag1.'),
    ('Environment', 'Optional. Output subfolder for the export, lookup subfolder for a -JsonFolder import, and a filter (-Environment). Defaults to Default.'),
    ('Port', 'Optional. The admin port, 1-65535. Defaults to 9443.'),
    ('IniFile', 'Optional. The kept deployment INI of the new appliance: a file name resolved under -IniFolder (default: the folder of this workbook) or a full path; several rows may name one INI. Blank in Deploy and Cycle: the row deploys from an export, its own or the one of the row CloneFrom names (saved with -Mode Export -SaveBaseline). In Verify the INI gives the intent of check 7; blank there means no intent.'),
    ('Enabled', 'Required. Y, Yes, True or 1 runs the row; N, No, False, 0 or blank leaves it out (the run lists it); any other value or a missing column stops the run before anything is done.'),
    ('AuthMode', 'Optional. JWT (default): the local admin password goes to the appliance once and a short-lived token is used afterwards. Basic: the password on every request. SAML: a browser login at the identity provider for an appliance whose admin SAML is on (the local admin is disabled there); needs a console and a supported browser on the machine running the script.'),
    ('IdpGroup', 'Optional, SAML rows only. Appliances sharing one identity provider. One browser login per group; the cookies of the first appliance are tried on the next one, and a refusal means one more login for it.'),
    ('Order', 'Optional. A whole number. Rows run in ascending order; blank runs last, ties keep the sheet order. Import runs one appliance at a time in this order. In Cycle the block whose rows carry the smallest Order runs first, and inside a block the rows follow their own Order.'),
    ('Pair', 'Optional, Cycle. The name of a block: the rows sharing one Pair value are replaced together, in one block; blocks run one after the other. A row with a blank Pair is a block of its own. In an in-place run the rows of a block go down together when their uagdeploy children run in separate windows (Windows, -ThrottleLimit above 1), so the two members of one load-balanced pair must carry two DIFFERENT values (UAG1 and UAG3 as A, UAG2 and UAG4 as B); side by side the old appliances keep serving until each row\'s cut-over. Before 0.9.0 the column meant "behind one load balancer, never both down": a workbook written for 0.8.x needs this column revised.'),
    ('NewName', 'Optional. The VM name of the new appliance. Blank: the VM takes the name= of the IniFile. Filled with another name: Deploy and Cycle deploy the VM under it (the INI itself is never written) and Verify looks for the VM under it. At most 32 characters; letters, digits, ".", "-", "_" and spaces.'),
    ('VmName', 'Read by Deploy and Cycle; Export, Verify and Import ignore it. The vCenter name of the VM of the appliance at Fqdn (the one being replaced) when it differs from Name; blank means the VM is named like Name. Deploy and Cycle read where this VM lives in vCenter (datacenter, cluster, host, datastore, networks) to fill the vSphere keys the IniFile lacks; a VM not found only means nothing is copied. With -InPlace every selected row is looked up in vCenter and a row whose VM is not found, is powered off or shares its name with another VM is refused. The in-place cycle shuts this VM down through vCenter after the export and keeps it powered off as the rollback. The name= of the IniFile must differ from it, unless the new VM goes to another VM folder (since 0.11.7, not yet proven in the lab) or -RenameOld is given: each old VM is then renamed to <its name>-old (the suffix of -OldVmSuffix) before its shutdown, the new VM may carry the old name, and this column keeps the name the VM carries BEFORE the rename. -AllowOverwrite in place of -RenameOld lets ovftool delete the old VM after the export.'),
    ('CloneFrom', 'Optional, Deploy and Cycle, read only when IniFile is blank. The Name of another row: this row deploys from the export of the named row (its baseline), a new appliance made like a sibling. Give the new appliance its own addresses and names with override columns, and its VM name with NewName. Blank with a blank IniFile: the row deploys from its own export.'),
    ('Notes', None),
    ('', 'All rows are EXAMPLE values (example.com is a placeholder domain). Replace them with the appliances of the fleet.'),
    ('', 'Do not store passwords or secrets in this file. The script prompts for each credential once, or reads it from a SecretManagement vault.'),
    ('', 'Keep the sheet name UAGs, or pass -WorksheetName. Columns outside the thirteen above are ignored and named at the start of the run, with one exception: override columns.'),
    ('', 'Override columns (optional). A column headed with a section and a key of the INI, written [Section] key, for example [General] ip0 or [Horizon] blastExternalUrl, sets this key for each row whose cell is filled; a blank cell leaves the value of the INI. Deploy and Cycle apply it to the copy of the INI they deploy (the INI file itself is never written), and Verify reads the INI with it. With such columns several rows may name one INI, each with its own NewName, addresses and names. Never use one for a password or a secret: the run stops.'),
    ('', 'Treat this file as internal: it reveals the appliance host names, the identity provider groups and the block composition of the fleet.'),
]

wb = Workbook()
ws = wb.active
ws.title = 'UAGs'
head_font = Font(bold=True, color='FFFFFF')
head_fill = PatternFill('solid', fgColor='1F4E78')
cell_fill = PatternFill('solid', fgColor='DDEBF7')
thin = Side(style='thin', color='BFBFBF')
border = Border(left=thin, right=thin, top=thin, bottom=thin)
ws.append(columns)
for c in range(1, len(columns) + 1):
    cell = ws.cell(row=1, column=c)
    cell.font = head_font; cell.fill = head_fill; cell.border = border
    cell.alignment = Alignment(horizontal='center')
for r in rows:
    ws.append(r)
for r in range(2, len(rows) + 2):
    for c in range(1, len(columns) + 1):
        cell = ws.cell(row=r, column=c)
        cell.fill = cell_fill; cell.border = border
        cell.number_format = '@'
widths = [26, 10, 13, 7, 18, 9, 10, 11, 7, 6, 14, 12]
for i, w in enumerate(widths, start=1):
    ws.column_dimensions[get_column_letter(i)].width = w
ws.freeze_panes = 'A2'

rs = wb.create_sheet('README')
rs.column_dimensions['A'].width = 16
rs.column_dimensions['B'].width = 110
for i, (a, b) in enumerate(readme, start=1):
    rs.cell(row=i, column=1, value=a)
    if b is not None:
        rs.cell(row=i, column=2, value=b)
    if b is None or a == 'Column':
        rs.cell(row=i, column=1).font = Font(bold=True)
        if a == 'Column':
            rs.cell(row=i, column=2).font = Font(bold=True)
    rs.cell(row=i, column=2).alignment = Alignment(wrap_text=True, vertical='top')
    rs.cell(row=i, column=1).alignment = Alignment(vertical='top')
wb.properties.creator = 'UAG-Automated-Deploy.ps1'
wb.properties.title = 'UAG fleet workbook template'
wb.save(out_xlsx)
with open(out_csv, 'w', newline='', encoding='utf-8') as f:
    w = csv.writer(f, lineterminator='\n')
    w.writerow(columns)
    for r in rows:
        w.writerow(r)
print('written', out_xlsx, out_csv)
