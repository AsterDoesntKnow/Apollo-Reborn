#import "ApolloFilterAddPrompt.h"

static BOOL ApolloFilterPromptHasText(NSString *text) {
    return [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length > 0;
}

void ApolloFilterPresentAddPrompt(UIViewController *presenter,
                                  NSString *title,
                                  NSString *message,
                                  NSString *placeholder,
                                  void (^onAdd)(NSString *text)) {
    if (!presenter) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = placeholder;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.spellCheckingType = UITextSpellCheckingTypeNo;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.returnKeyType = UIReturnKeyDone;
    }];

    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    UIAlertAction *add = [UIAlertAction actionWithTitle:@"Add" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *text = weakAlert.textFields.firstObject.text ?: @"";
        if (!ApolloFilterPromptHasText(text) || !onAdd) return;
        onAdd(text);
        // Confirmation haptic: every add (keyword, subreddit, tag, flair) lands
        // here, so one success tick covers all of them. Fired after onAdd, which
        // returns nothing, so this fires for any non-empty entry the user confirmed.
        [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
    }];
    add.enabled = NO;
    [alert addAction:add];
    alert.preferredAction = add;

    // The field keeps the action alive; the action only holds the button weakly,
    // so nothing here outlives the alert.
    __weak UIAlertAction *weakAdd = add;
    [alert.textFields.firstObject addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
        UITextField *field = (UITextField *)action.sender;
        weakAdd.enabled = ApolloFilterPromptHasText(field.text ?: @"");
    }] forControlEvents:UIControlEventEditingChanged];

    [presenter presentViewController:alert animated:YES completion:nil];
}
