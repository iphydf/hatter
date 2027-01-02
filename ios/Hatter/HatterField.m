#import "HatterField.h"
#import "HatterControls.h"
#include "UIBridge.h"

static const CGFloat kSide = 16, kEnd = 12, kNameEnd = 8, kCorner = 10;

static __weak HatterField *focusedField;

@interface HatterField () <UITextViewDelegate, UITextFieldDelegate>
@end

@implementation HatterField {
    /* Only one of these exists, depending on the input type. */
    UITextField *_line;
    UITextView *_lines;
    UILabel *_placeholder;
    UILabel *_caption;
    /* VoiceOver reads this instead of the name. */
    NSString *_label;
}

- (instancetype)init
{
    if ((self = [super initWithFrame:CGRectZero])) {
        _font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        _corner = NAN;
        _text = @"";
        _placeholder = [[UILabel alloc] init];
        _placeholder.textColor = UIColor.placeholderTextColor;
        [self addSubview:_placeholder];
        _caption = [[UILabel alloc] init];
        _caption.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
        _caption.adjustsFontForContentSizeCategory = YES;
        _caption.textColor = UIColor.secondaryLabelColor;
        [self addSubview:_caption];
        self.layer.borderWidth = 1;
        [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(focus)]];
        [self make];
    }
    return self;
}

- (UIView *)input
{
    return _line ?: _lines;
}

- (void)make
{
    const BOOL focused = self.input.isFirstResponder;
    [_line removeFromSuperview];
    [_lines removeFromSuperview];
    _line = nil;
    _lines = nil;
    if (_inputType == UI_INPUT_MULTILINE) {
        _lines = [[UITextView alloc] init];
        _lines.delegate = self;
        _lines.backgroundColor = UIColor.clearColor;
        _lines.textContainerInset = UIEdgeInsetsZero;
        _lines.textContainer.lineFragmentPadding = 0;
        _lines.text = _text;
        [self addSubview:_lines];
    } else {
        _line = [[UITextField alloc] init];
        _line.delegate = self;
        [_line addTarget:self action:@selector(typed) forControlEvents:UIControlEventEditingChanged];
        _line.text = _text;
        if (_inputType == UI_INPUT_PASSWORD) {
            _line.secureTextEntry = YES;
            /* iOS takes some pages for a sign-up form. Then it suggests a new password
             * and doesn't show the keyboard. It doesn't do that for codes. */
            _line.textContentType = UITextContentTypeOneTimeCode;
        }
        _line.keyboardType = _inputType == UI_INPUT_NUMBER ? UIKeyboardTypeDecimalPad : UIKeyboardTypeDefault;
        _line.autocapitalizationType = UITextAutocapitalizationTypeNone;
        if (_inputType == UI_INPUT_PASSWORD || _inputType == UI_INPUT_ADDRESS) {
            _line.autocorrectionType = UITextAutocorrectionTypeNo;
            _line.spellCheckingType = UITextSpellCheckingTypeNo;
        }
        [self addSubview:_line];
    }
    /* VoiceOver should only find the input. The input has the other texts as label and
     * hint. */
    self.accessibilityElements = @[self.input];
    [self style];
    if (focused) {
        [self focus];
    }
}

- (void)style
{
    _line.font = _font;
    _lines.font = _font;
    _placeholder.font = _font;
    UIColor *colour = _textColor ?: UIColor.labelColor;
    _line.textColor = colour;
    _lines.textColor = colour;
    _placeholder.text = _hint;
    _placeholder.hidden = _text.length > 0;
    _caption.text = _name;
    _caption.hidden = _name.length == 0;
    NSString *label = _label ?: _name;
    self.input.accessibilityLabel = label.length > 0 ? label : _hint;
    self.input.accessibilityHint = label.length > 0 ? _hint : nil;
    const BOOL focused = self.input.isFirstResponder;
    self.layer.borderColor = (focused ? self.tintColor : UIColor.separatorColor).CGColor;
    _caption.textColor = focused ? self.tintColor : UIColor.secondaryLabelColor;
    [self setNeedsLayout];
}

- (void)setInputType:(int)inputType
{
    if (inputType != _inputType) {
        _inputType = inputType;
        [self make];
    }
}

/* Ignore the same text, because setting it would move the cursor. */
- (void)setText:(NSString *)text
{
    if ([_text isEqualToString:text]) {
        return;
    }
    _text = [text copy];
    if (_line) {
        _line.text = _text;
    } else {
        _lines.text = _text;
    }
    [self style];
}

SETTER(NSString *, Hint, _hint, style)
SETTER(NSString *, Name, _name, style)
SETTER(UIFont *, Font, _font, style)
SETTER(UIColor *, TextColor, _textColor, style)
SETTER(CGFloat, Corner, _corner, setNeedsLayout)
SETTER(NSInteger, MaxLines, _maxLines, setNeedsLayout)
/* VoiceOver reads the input and not this view. */
SETTER(NSString *, AccessibilityLabel, _label, style)

- (void)focus
{
    [self.input becomeFirstResponder];
}

+ (void)scrollToFocused
{
    [focusedField scrollIntoView];
}

/* UIKit only scrolls to the input, so the keyboard would cover our border. */
- (void)scrollIntoView
{
    UIView *view = self.superview;
    while (view && ![view isKindOfClass:[UIScrollView class]]) {
        view = view.superview;
    }
    const CGRect box = [self convertRect:self.bounds toView:view];
    if (self.input.isFirstResponder && box.size.height < view.bounds.size.height) {
        [(UIScrollView *)view scrollRectToVisible:box animated:NO];
    }
}

- (void)began
{
    focusedField = self;
    [self style];
    [self scrollIntoView];
}

/* ---- Editing ---- */

- (void)take:(NSString *)text
{
    _text = [text copy];
    _placeholder.hidden = _text.length > 0;
    if (self.edited) {
        self.edited(_text);
    }
}

- (void)typed
{
    [self take:_line.text ?: @""];
}

- (void)textViewDidChange:(UITextView *)textView
{
    [self take:textView.text];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField
{
    [textField resignFirstResponder];
    return YES;
}

- (void)textFieldDidBeginEditing:(UITextField *)textField
{
    [self began];
}

- (void)textFieldDidEndEditing:(UITextField *)textField
{
    [self style];
}

- (void)textViewDidBeginEditing:(UITextView *)textView
{
    [self began];
}

- (void)textViewDidEndEditing:(UITextView *)textView
{
    [self style];
}

/* Update the border, because layers don't support dynamic colours. */
- (void)traitCollectionDidChange:(UITraitCollection *)previous
{
    [super traitCollectionDidChange:previous];
    [self style];
}

/* ---- Layout ---- */

/* Get the vertical position of the text. */
- (CGFloat)top
{
    return _caption.hidden ? kEnd : kNameEnd + ceil(_caption.font.lineHeight) + 2;
}

- (CGFloat)textHeight:(CGFloat)width
{
    const CGFloat line = ceil(_font.lineHeight);
    if (!_lines) {
        return line;
    }
    CGFloat height = MAX(line, ceil([_lines sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)].height));
    if (_maxLines > 0) {
        height = MIN(height, line * _maxLines);
    }
    return height;
}

- (CGSize)sizeThatFits:(CGSize)size
{
    const CGFloat width = size.width == CGFLOAT_MAX ? 240 : size.width;
    const CGFloat bottom = _caption.hidden ? kEnd : kNameEnd;
    return CGSizeMake(width, self.top + [self textHeight:width - 2 * kSide] + bottom);
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    const CGSize box = self.bounds.size;
    self.layer.cornerRadius = MIN(isnan(_corner) ? kCorner : _corner, box.height / 2);
    const CGFloat width = MAX(0, box.width - 2 * kSide);
    _caption.frame = CGRectMake(kSide, kNameEnd, width, ceil(_caption.font.lineHeight));
    const CGFloat bottom = _caption.hidden ? kEnd : kNameEnd;
    const CGFloat height = MAX(0, box.height - self.top - bottom);
    self.input.frame = CGRectMake(kSide, self.top, width, height);
    _placeholder.frame = CGRectMake(kSide, self.top, width, MIN(height, ceil(_font.lineHeight)));
    /* Only scroll if the text doesn't fit. */
    _lines.scrollEnabled = [self textHeight:width] > height || (_maxLines > 0 && _lines.contentSize.height > height + 1);
}

@end
