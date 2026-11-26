require('dotenv').config();
const express = require('express');
const cors = require('cors');
const cron = require('node-cron');
const { v4: uuidv4 } = require('uuid');
const { GoogleGenAI } = require('@google/genai');

const app = express();
app.use(cors());
app.use(express.json());

const PORT = process.env.PORT || 3000;
const ai = process.env.GEMINI_API_KEY
  ? new GoogleGenAI({ apiKey: process.env.GEMINI_API_KEY })
  : null;

// In-memory store (replace with MongoDB/PostgreSQL for production)
const users = [
  { id: 'u1', name: 'You (Payer)', upi: 'you@okaxis' },
  { id: 'u2', name: 'Aarav', upi: 'aarav@okicici' },
  { id: 'u3', name: 'Diya', upi: 'diya@oksbi' },
  { id: 'u4', name: 'Rohan', upi: 'rohan@okhdfc' }
];

const groups = [
  { id: 'g1', name: 'Flatmates & Weekend Trips', memberIds: ['u1', 'u2', 'u3', 'u4'] }
];

// Each expense has:
// id, title, category, totalAmount, payerId, groupId, dueDate (ISO), createdAt,
// shares: [{ userId, userName, amount, status: 'PENDING_ACCEPT' | 'ACCEPTED' | 'REJECTED' | 'PAID_CLAIMED' | 'CONFIRMED' }]
let expenses = [
  {
    id: 'exp-101',
    title: 'Truffles Dinner',
    category: 'Food & Dining',
    totalAmount: 2400,
    payerId: 'u1',
    groupId: 'g1',
    dueDate: new Date(Date.now() + 11 * 60 * 60 * 1000).toISOString(), // 11 hours from now (triggers 12h reminder)
    createdAt: new Date(Date.now() - 2 * 24 * 60 * 60 * 1000).toISOString(),
    shares: [
      { userId: 'u2', userName: 'Aarav', amount: 600, status: 'ACCEPTED' },
      { userId: 'u3', userName: 'Diya', amount: 600, status: 'PAID_CLAIMED' },
      { userId: 'u4', userName: 'Rohan', amount: 600, status: 'PENDING_ACCEPT' }
    ]
  },
  {
    id: 'exp-102',
    title: 'Uber Airport Cab',
    category: 'Transport',
    totalAmount: 1200,
    payerId: 'u1',
    groupId: 'g1',
    dueDate: new Date().toISOString(), // Due today (triggers due-day reminder)
    createdAt: new Date(Date.now() - 4 * 24 * 60 * 60 * 1000).toISOString(),
    shares: [
      { userId: 'u2', userName: 'Aarav', amount: 400, status: 'CONFIRMED' },
      { userId: 'u3', userName: 'Diya', amount: 400, status: 'ACCEPTED' }
    ]
  },
  {
    id: 'exp-103',
    title: 'Swiggy Instamart Groceries',
    category: 'Groceries',
    totalAmount: 950,
    payerId: 'u1',
    groupId: 'g1',
    dueDate: new Date(Date.now() + 3 * 24 * 60 * 60 * 1000).toISOString(),
    createdAt: new Date(Date.now() - 1 * 24 * 60 * 60 * 1000).toISOString(),
    shares: [
      { userId: 'u2', userName: 'Aarav', amount: 475, status: 'ACCEPTED' }
    ]
  }
];

let notifications = [];

function pushNotification(userId, type, title, body, expenseId) {
  notifications.unshift({
    id: uuidv4(),
    userId,
    type, // 'SHARE_REQUEST' | 'REMINDER_12H' | 'REMINDER_DUE_DAY' | 'CONFIRM_PAYMENT'
    title,
    body,
    expenseId,
    read: false,
    createdAt: new Date().toISOString()
  });
}

// Seed initial notifications so the app demonstrates every flow immediately
pushNotification(
  'u1',
  'CONFIRM_PAYMENT',
  'Confirm Payment from Diya',
  'Diya clicked Paid for ₹600 on "Truffles Dinner". Click Payment Done to confirm.',
  'exp-101'
);
pushNotification(
  'u4',
  'SHARE_REQUEST',
  'Accept/Reject Group Share',
  'You (Payer) split ₹2,400 for "Truffles Dinner". Your share is ₹600.',
  'exp-101'
);

// Helper: Fallback local analytics when Gemini AI is overloaded or missing API key
function buildFallbackSummary(userExpenses) {
  let totalSpent = 0;
  const categoryTotals = {};

  for (const exp of userExpenses) {
    totalSpent += Number(exp.totalAmount || 0);
    const cat = exp.category || 'General';
    categoryTotals[cat] = (categoryTotals[cat] || 0) + Number(exp.totalAmount || 0);
  }

  let topCategory = 'None';
  let topAmount = 0;
  for (const [cat, amt] of Object.entries(categoryTotals)) {
    if (amt > topAmount) {
      topAmount = amt;
      topCategory = cat;
    }
  }

  const basicSuggestions = [
    topCategory !== 'None'
      ? `Your highest spending category is ${topCategory} (₹${topAmount.toFixed(0)}). Setting a weekly cap could cut costs by 10–15%.`
      : 'Log a few expenses to unlock category-specific insights.',
    'Follow up on pending group shares before the due date so your personal cash flow stays balanced.',
    'Batch small food and grocery orders to avoid repeated delivery and platform fees.'
  ];

  return {
    totalSpent,
    categoryBreakdown: categoryTotals,
    topCategory,
    topAmount,
    aiSummary: `You spent ₹${totalSpent.toFixed(0)} across ${userExpenses.length} tracked payments, with ${topCategory} taking the maximum share at ₹${topAmount.toFixed(0)}.`,
    suggestions: basicSuggestions
  };
}

// ==========================================
// ROUTES: Users, Groups, Expenses & Notifications
// ==========================================
app.get('/api/bootstrap', (req, res) => {
  res.json({ users, groups, expenses, notifications });
});

// Requirement 1: Create group expense after payer confirms "Yes, it was a group payment"
app.post('/api/expenses/group', (req, res) => {
  const { title, category, totalAmount, payerId, groupId, dueDate, memberIds } = req.body;
  if (!title || !totalAmount || !memberIds || memberIds.length === 0) {
    return res.status(400).json({ error: 'title, totalAmount, and memberIds are required.' });
  }

  // Split equally across payer + selected borrowers
  const splitCount = memberIds.length + 1;
  const shareAmount = Math.round((Number(totalAmount) / splitCount) * 100) / 100;

  const shares = memberIds.map((mId) => {
    const u = users.find((user) => user.id === mId) || { id: mId, name: mId };
    return {
      userId: u.id,
      userName: u.name,
      amount: shareAmount,
      status: 'PENDING_ACCEPT'
    };
  });

  const newExpense = {
    id: `exp-${Date.now()}`,
    title,
    category: category || 'General',
    totalAmount: Number(totalAmount),
    payerId: payerId || 'u1',
    groupId: groupId || 'g1',
    dueDate: dueDate || new Date(Date.now() + 2 * 24 * 60 * 60 * 1000).toISOString(),
    createdAt: new Date().toISOString(),
    shares
  };

  expenses.unshift(newExpense);

  // Send Accept/Reject notification to every borrower in the group
  const payer = users.find((u) => u.id === newExpense.payerId);
  for (const share of shares) {
    pushNotification(
      share.userId,
      'SHARE_REQUEST',
      'New Group Payment Split',
      `${payer ? payer.name : 'Payer'} paid ₹${newExpense.totalAmount} for "${newExpense.title}". Accept or reject your ₹${share.amount} share.`,
      newExpense.id
    );
  }

  res.status(201).json(newExpense);
});

// Requirement 1b: Borrower accepts or rejects their share
app.post('/api/expenses/:id/respond', (req, res) => {
  const { userId, action } = req.body; // action: 'ACCEPT' | 'REJECT'
  const expense = expenses.find((e) => e.id === req.params.id);
  if (!expense) return res.status(404).json({ error: 'Expense not found' });

  const share = expense.shares.find((s) => s.userId === userId);
  if (!share) return res.status(404).json({ error: 'Share not found for user' });

  share.status = action === 'ACCEPT' ? 'ACCEPTED' : 'REJECTED';

  pushNotification(
    expense.payerId,
    'SHARE_RESPONSE',
    `Share ${action === 'ACCEPT' ? 'Accepted' : 'Rejected'}`,
    `${share.userName} ${action === 'ACCEPT' ? 'accepted' : 'rejected'} their ₹${share.amount} share for "${expense.title}".`,
    expense.id
  );

  res.json(expense);
});

// Requirement 3a: Borrower clicks "Paid" button
app.post('/api/expenses/:id/mark-paid', (req, res) => {
  const { userId } = req.body;
  const expense = expenses.find((e) => e.id === req.params.id);
  if (!expense) return res.status(404).json({ error: 'Expense not found' });

  const share = expense.shares.find((s) => s.userId === userId);
  if (!share) return res.status(404).json({ error: 'Share not found' });

  share.status = 'PAID_CLAIMED';

  // Notify OG Payer to verify and click "Payment Done"
  pushNotification(
    expense.payerId,
    'CONFIRM_PAYMENT',
    'Verify Borrower Repayment',
    `${share.userName} marked ₹${share.amount} as Paid for "${expense.title}". Confirm by clicking Payment Done.`,
    expense.id
  );

  res.json(expense);
});

// Requirement 3b: OG Payer clicks "Payment Done" (or rejects claim)
app.post('/api/expenses/:id/confirm-payment', (req, res) => {
  const { borrowerId, confirmed } = req.body;
  const expense = expenses.find((e) => e.id === req.params.id);
  if (!expense) return res.status(404).json({ error: 'Expense not found' });

  const share = expense.shares.find((s) => s.userId === borrowerId);
  if (!share) return res.status(404).json({ error: 'Share not found' });

  share.status = confirmed ? 'CONFIRMED' : 'ACCEPTED';

  pushNotification(
    borrowerId,
    'PAYMENT_VERIFIED',
    confirmed ? 'Payment Confirmed!' : 'Payment Not Received',
    confirmed
      ? `Payer confirmed receipt of ₹${share.amount} for "${expense.title}".`
      : `Payer marked ₹${share.amount} for "${expense.title}" as not received yet.`,
    expense.id
  );

  res.json(expense);
});

// Requirement 2: Reminder Check (12 hours before & on the day of last repayment date)
function runRepaymentReminderCheck() {
  const now = new Date();
  let triggeredCount = 0;

  for (const exp of expenses) {
    const due = new Date(exp.dueDate);
    const hoursLeft = (due.getTime() - now.getTime()) / (1000 * 60 * 60);
    const isSameDay =
      due.getFullYear() === now.getFullYear() &&
      due.getMonth() === now.getMonth() &&
      due.getDate() === now.getDate();

    for (const share of exp.shares) {
      if (share.status === 'CONFIRMED' || share.status === 'REJECTED') continue;

      // 12 hours before deadline window (between 0 and 12.5 hours remaining)
      if (hoursLeft > 0 && hoursLeft <= 12.5 && !share.reminded12h) {
        share.reminded12h = true;
        triggeredCount++;
        pushNotification(
          share.userId,
          'REMINDER_12H',
          '⏰ 12-Hour Repayment Reminder',
          `Only ~${Math.ceil(hoursLeft)}h left to repay ₹${share.amount} for "${exp.title}" to the payer!`,
          exp.id
        );
      }

      // On the last day of repayment
      if (isSameDay && !share.remindedDueDay) {
        share.remindedDueDay = true;
        triggeredCount++;
        pushNotification(
          share.userId,
          'REMINDER_DUE_DAY',
          '🚨 Final Day to Repay Share',
          `Today is the last day to repay ₹${share.amount} for "${exp.title}". Please pay and tap Paid.`,
          exp.id
        );
      }
    }
  }
  return triggeredCount;
}

// Run reminder check every 15 minutes automatically + expose manual trigger for testing
cron.schedule('*/15 * * * *', runRepaymentReminderCheck);

app.post('/api/reminders/check-now', (req, res) => {
  const count = runRepaymentReminderCheck();
  res.json({ triggered: count, notifications });
});
// ==========================================
// Requirement 4: MONEY BUDDY AI (Summary, Smart Suggestions, Q&A + Overload Fallback)
// ==========================================
async function generateSmartContent(prompt, asJson = false) {
  const models = ['gemini-3.8-flash',
    'gemini-3.5-flash-lite',
    'gemini-3.5-flash',
    'gemini-3.6-flash'
  ];
  let lastErr;

  for (const modelName of models) {
    for (let attempt = 1; attempt <= 2; attempt++) {
      try {
        const response = await ai.models.generateContent({
          model: modelName,
          contents: prompt,
          ...(asJson ? { config: { responseMimeType: 'application/json' } } : {}),
        });
        return response.text || '';
      } catch (err) {
        lastErr = err;
        const status = err.status || 0;
        // If 503 (overloaded) or 429 (rate limit), wait 1s and retry/switch model
        if (status === 503 || status === 429) {
          await new Promise((r) => setTimeout(r, 1000 * attempt));
          continue;
        }
        // If 404 (model name not enabled on this key), try next model immediately
        if (status === 404) break;
        throw err;
      }
    }
  }
  throw lastErr;
}
app.get('/api/ai/summary', async (req, res) => {
  const fallback = buildFallbackSummary(expenses);

  if (!ai) {
    return res.json({
      ...fallback,
      aiStatus: 'FALLBACK',
      warning: 'Gemini API key not configured. Showing offline smart calculations & basic suggestions.'
    });
  }

  try {
    const prompt = `You are Money Buddy AI inside Kuber, a personal & group expense tracker in India (currency INR ₹).
Analyze these expenses: ${JSON.stringify(expenses)}
Return ONLY valid JSON with:
- "aiSummary": 2 concise sentences summarizing total spent, category breakdown, and what took the maximum amount
- "suggestions": an array of 3 short, actionable smart money-saving suggestions based on their exact spending`;

    const text = await generateSmartContent(prompt, true);
    const rawText = text.replace(/```json|```/g, '').trim();
    const parsed = JSON.parse(rawText);

    return res.json({
      ...fallback,
      aiSummary: parsed.aiSummary || fallback.aiSummary,
      suggestions: Array.isArray(parsed.suggestions) && parsed.suggestions.length > 0
        ? parsed.suggestions
        : fallback.suggestions,
      aiStatus: 'LIVE'
    });
  } catch (err) {
    console.error('Gemini Summary Error:', err.status || err.message);
    const isOverloaded = err.status === 503 || err.status === 429;
    return res.json({
      ...fallback,
      aiStatus: 'OVERLOADED_FALLBACK',
      warning: isOverloaded
        ? 'Money Buddy AI is currently experiencing high demand (503). Showing local spending totals & basic suggestions.'
        : 'AI service temporarily unreachable. Showing basic local suggestions instead.'
    });
  }
});

app.post('/api/ai/ask', async (req, res) => {
  const { question } = req.body;
  if (!question) return res.status(400).json({ error: 'Question is required' });

  const fallback = buildFallbackSummary(expenses);

  if (!ai) {
    return res.json({
      answer: `[Offline Money Buddy] Based on your tracked expenses, your total spending is ₹${fallback.totalSpent.toFixed(0)} and your top category is ${fallback.topCategory} (₹${fallback.topAmount.toFixed(0)}). Add GEMINI_API_KEY in backend/.env for full conversational answers.`,
      aiStatus: 'FALLBACK'
    });
  }

  try {
    const prompt = `You are Money Buddy AI, a helpful personal finance assistant.
User's expense data (in INR ₹): ${JSON.stringify(expenses)}
User's question: "${question}"
Answer clearly, concisely, and practically using their actual numbers.`;

    const answerText = await generateSmartContent(prompt, false);
    return res.json({
      answer: answerText,
      aiStatus: 'LIVE'
    });
  } catch (err) {
    console.error('Gemini Ask Error:', err.status || err.message);
    return res.status(503).json({
      error: 'AI_OVERLOADED',
      message: 'Money Buddy AI is currently overloaded. Please try again in a few seconds.',
      fallbackAnswer: `Quick local stats while AI recovers: Total spent is ₹${fallback.totalSpent.toFixed(0)}, with ${fallback.topCategory} taking the max amount (₹${fallback.topAmount.toFixed(0)}).`
    });
  }
});
app.listen(PORT, () => {
  console.log(`Kuber Backend running on http://localhost:${PORT}`);
});
