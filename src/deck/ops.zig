const types = @import("ops/types.zig");
const chars = @import("ops/chars.zig");
const text = @import("ops/text.zig");
const geometry = @import("ops/geometry.zig");
const elements = @import("ops/elements.zig");
const setters = @import("ops/setters.zig");
const table = @import("ops/table.zig");
const slides = @import("ops/slides.zig");

pub const Box = types.Box;
pub const StyleChange = types.StyleChange;
pub const StyleSummary = types.StyleSummary;
pub const Order = types.Order;
pub const AlignTo = types.AlignTo;
pub const CellRef = types.CellRef;

pub const nextChar = chars.nextChar;
pub const prevChar = chars.prevChar;
pub const wordStart = chars.wordStart;
pub const wordEnd = chars.wordEnd;
pub const paragraphStart = chars.paragraphStart;
pub const paragraphEnd = chars.paragraphEnd;

pub const styleAt = text.styleAt;
pub const insertText = text.insertText;
pub const deleteText = text.deleteText;
pub const applyStyle = text.applyStyle;
pub const summary = text.summary;
pub const mergeSummary = text.mergeSummary;
pub const setPlain = text.setPlain;
pub const normalize = text.normalize;
pub const setLink = text.setLink;
pub const linkAt = text.linkAt;

pub const addText = elements.addText;
pub const addShape = elements.addShape;
pub const addImage = elements.addImage;
pub const addSvg = elements.addSvg;
pub const addTable = elements.addTable;
pub const removeIds = elements.removeIds;
pub const duplicateIds = elements.duplicateIds;
pub const cloneIds = elements.cloneIds;
pub const freeElements = elements.freeElements;
pub const pasteElements = elements.pasteElements;
pub const reorder = elements.reorder;
pub const alignIds = elements.alignIds;
pub const distribute = elements.distribute;
pub const moveIds = elements.moveIds;

pub const elementBox = geometry.elementBox;
pub const rotatedBox = geometry.rotatedBox;
pub const bounds = geometry.bounds;
pub const contains = geometry.contains;
pub const hitTest = geometry.hitTest;
pub const idsInBox = geometry.idsInBox;

pub const setFill = setters.setFill;
pub const setBorder = setters.setBorder;
pub const setRadii = setters.setRadii;
pub const setShadow = setters.setShadow;
pub const setOpacity = setters.setOpacity;
pub const setLocked = setters.setLocked;
pub const setRotation = setters.setRotation;
pub const normalizeAngle = setters.normalizeAngle;
pub const applyTextStyle = setters.applyTextStyle;
pub const textSummary = setters.textSummary;
pub const setAlign = setters.setAlign;
pub const setAnchor = setters.setAnchor;
pub const setLineHeight = setters.setLineHeight;
pub const setList = setters.setList;
pub const setSvgColor = setters.setSvgColor;
pub const setSvgStrokeWidth = setters.setSvgStrokeWidth;
pub const max_svg_stroke = setters.max_svg_stroke;
pub const setImageFit = setters.setImageFit;

pub const tableInsertRows = table.tableInsertRows;
pub const tableDeleteRow = table.tableDeleteRow;
pub const tableInsertCols = table.tableInsertCols;
pub const tableDeleteCol = table.tableDeleteCol;
pub const tableCellAt = table.tableCellAt;
pub const tableCellBox = table.tableCellBox;
pub const tableFit = table.tableFit;

pub const newDeck = slides.newDeck;
pub const addSlide = slides.addSlide;
pub const duplicateSlide = slides.duplicateSlide;
pub const deleteSlide = slides.deleteSlide;
pub const moveSlide = slides.moveSlide;
